output "aws_account_id" {
  description = "Put this in the GitHub repo variable AWS_ACCOUNT_ID"
  value       = local.account_id
}

output "state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "build_role_arn" {
  value = aws_iam_role.gha_build.arn
}

output "deploy_role_arn" {
  value = aws_iam_role.gha_deploy.arn
}

output "subdomain_zone_id" {
  description = "Pass to infra/main as hosted_zone_id"
  value       = try(aws_route53_zone.subdomain[0].zone_id, "")
}

output "subdomain_name_servers" {
  description = "Name servers to add as an NS record for the subdomain in the parent zone (c-loud.am)"
  value       = try(aws_route53_zone.subdomain[0].name_servers, [])
}
