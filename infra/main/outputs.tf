output "app_url" {
  description = "Open this in a browser"
  value       = local.use_domain ? "https://${var.domain_name}" : "http://${aws_lb.this.dns_name}"
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "ecs_cluster" {
  value = aws_ecs_cluster.this.name
}
