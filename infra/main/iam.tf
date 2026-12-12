# Least-privilege IAM for the ECS services. Every service gets TWO roles of its own:
#
#   execution role — used by ECS itself to START the container:
#       pull this service's image from ECR, write its logs, and read ONLY its own DB secret.
#   task role      — used by the application code while it RUNS:
#       carts  -> only its DynamoDB table
#       orders -> only send to its SQS queue
#       ui, catalog, checkout -> no AWS permissions at all (they only talk to databases / HTTP)

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------- execution roles
resource "aws_iam_role" "execution" {
  for_each           = local.services
  name               = "${var.name}-app-${each.key}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

data "aws_iam_policy_document" "execution" {
  for_each = local.services

  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this API has no resource-level scoping
  }
  statement {
    sid       = "PullOwnImageOnly"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = ["arn:aws:ecr:${var.aws_region}:${data.aws_caller_identity.current.account_id}:repository/${var.name}-${each.value.image}"]
  }
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.ecs.arn}:log-stream:${each.key}/*"]
  }

  # Only services that have secrets get this statement, and only for their own secret.
  dynamic "statement" {
    for_each = length(each.value.secrets) > 0 ? [1] : []
    content {
      sid       = "ReadOwnDbSecretOnly"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = distinct([for v in values(each.value.secrets) : split(":password", v)[0]])
    }
  }
}

resource "aws_iam_role_policy" "execution" {
  for_each = local.services
  name     = "execution"
  role     = aws_iam_role.execution[each.key].id
  policy   = data.aws_iam_policy_document.execution[each.key].json
}

# ---------------------------------------------------------------- task roles
resource "aws_iam_role" "task" {
  for_each           = local.services
  name               = "${var.name}-app-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

# carts: exactly the DynamoDB calls DynamoDBCartService.java makes, on its table + index only.
data "aws_iam_policy_document" "carts" {
  statement {
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
    ]
    resources = [
      aws_dynamodb_table.carts.arn,
      "${aws_dynamodb_table.carts.arn}/index/*",
    ]
  }
}

resource "aws_iam_role_policy" "carts" {
  name   = "dynamodb-carts-table"
  role   = aws_iam_role.task["carts"].id
  policy = data.aws_iam_policy_document.carts.json
}

# orders: publish events to its one queue.
data "aws_iam_policy_document" "orders" {
  statement {
    actions   = ["sqs:GetQueueUrl", "sqs:GetQueueAttributes", "sqs:SendMessage"]
    resources = [aws_sqs_queue.orders_events.arn]
  }
}

resource "aws_iam_role_policy" "orders" {
  name   = "sqs-orders-events"
  role   = aws_iam_role.task["orders"].id
  policy = data.aws_iam_policy_document.orders.json
}
