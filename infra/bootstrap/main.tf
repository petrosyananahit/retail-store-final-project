# Bootstrap: the few things that must exist BEFORE the pipeline can run.
# Run once, locally, with an admin login:  terraform init && terraform apply
#
#   1. S3 bucket for the main stack's Terraform state
#   2. ECR repositories for the 5 service images
#   3. GitHub OIDC identity provider (lets GitHub Actions log in to AWS without stored keys)
#   4. Two IAM roles for GitHub Actions, both usable ONLY from this repo's main branch:
#        - retail-gha-build  : may push images to our 5 ECR repos, nothing else
#        - retail-gha-deploy : may run Terraform for the main stack

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  # Folder names under src/ — each has its own Dockerfile.
  images = ["ui", "catalog", "cart", "checkout", "orders"]
}

# ---------------------------------------------------------------- 1. state bucket
resource "aws_s3_bucket" "tfstate" {
  bucket        = "${var.name}-tfstate-${local.account_id}"
  force_destroy = true # lets destroy remove the bucket even while it still holds state files and their old versions
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------------------------------------------------------------- 2. ECR repositories
resource "aws_ecr_repository" "this" {
  for_each             = toset(local.images)
  name                 = "${var.name}-${each.key}"
  image_tag_mutability = "IMMUTABLE" # every image is tagged with its git commit, never overwritten
  force_delete         = true
  image_scanning_configuration { scan_on_push = true }
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep only the 10 newest images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}

# ---------------------------------------------------------------- 3. GitHub OIDC provider
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  oidc_provider_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:aws:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

# Trust policy shared by both roles: only a workflow running on THIS repo's main branch.
# The repo is identified by name AND permanent numeric ids, so a repo later re-created
# under the same name cannot assume these roles.
data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:ref:refs/heads/main"]
    }
  }
}

# ---------------------------------------------------------------- 4a. build role (ECR push only)
resource "aws_iam_role" "gha_build" {
  name               = "${var.name}-gha-build"
  assume_role_policy = data.aws_iam_policy_document.github_trust.json
}

data "aws_iam_policy_document" "gha_build" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this API has no resource-level scoping
  }
  statement {
    sid = "PushToOurReposOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:DescribeImages",
    ]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }
}

resource "aws_iam_role_policy" "gha_build" {
  name   = "ecr-push"
  role   = aws_iam_role.gha_build.id
  policy = data.aws_iam_policy_document.gha_build.json
}

# ---------------------------------------------------------------- 4b. deploy role (runs Terraform)
resource "aws_iam_role" "gha_deploy" {
  name               = "${var.name}-gha-deploy"
  assume_role_policy = data.aws_iam_policy_document.github_trust.json
}

data "aws_iam_policy_document" "gha_deploy" {
  statement {
    sid       = "TerraformStateBucket"
    actions   = ["s3:ListBucket", "s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [aws_s3_bucket.tfstate.arn, "${aws_s3_bucket.tfstate.arn}/*"]
  }

  # The services the main stack is built from — and only in our region.
  statement {
    sid = "ManageStackServicesInOurRegion"
    actions = [
      "ec2:*",
      "elasticloadbalancing:*",
      "ecs:*",
      "servicediscovery:*",
      "rds:*",
      "elasticache:*",
      "dynamodb:*",
      "sqs:*",
      "logs:*",
      "secretsmanager:*", # RDS stores its generated master passwords here
      "acm:*",
      "ecr:DescribeRepositories",
      "ecr:DescribeImages",
      "kms:DescribeKey",
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:GenerateDataKey",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.aws_region]
    }
  }

  statement {
    sid       = "Route53ForOptionalDomain"
    actions   = ["route53:*"]
    resources = ["*"]
  }

  # IAM: only roles whose names start with "<name>-app-" (the ECS task roles the stack creates).
  statement {
    sid = "ManageOnlyAppRoles"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:GetRolePolicy",
      "iam:DeleteRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.name}-app-*"]
  }
  statement {
    sid       = "PassAppRolesToEcsOnly"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.name}-app-*"]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "ecs.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
        "rds.amazonaws.com",
        "elasticache.amazonaws.com",
      ]
    }
  }
}

resource "aws_iam_role_policy" "gha_deploy" {
  name   = "terraform-deploy"
  role   = aws_iam_role.gha_deploy.id
  policy = data.aws_iam_policy_document.gha_deploy.json
}

# ---------------------------------------------------------------- 5. our DNS subdomain
# A hosted zone for our subdomain of c-loud.am. The parent zone delegates it to us
# with an NS record that points to these name servers.
# It lives in the bootstrap (not the main stack) so its name servers never change on redeploy.
resource "aws_route53_zone" "subdomain" {
  count = var.subdomain == "" ? 0 : 1
  name  = var.subdomain
}
