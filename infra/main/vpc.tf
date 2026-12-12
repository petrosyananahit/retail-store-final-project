# ---------------------------------------------------------------------------
# 1. VPC — our own private network in AWS
# ---------------------------------------------------------------------------
# Layout (2 Availability Zones):
#   public   subnets -> load balancer + NAT gateway (the only things reachable from the internet)
#   private  subnets -> ECS tasks (can go OUT to the internet through the NAT, nobody can come in)
#   database subnets -> RDS + ElastiCache (no route to the internet at all)

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # needed for RDS / ElastiCache endpoint names

  tags = {
    Name = "${var.name}-${var.environment}-vpc"
  }
}
