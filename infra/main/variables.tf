variable "aws_region" {
  description = "AWS region to deploy into (must match infra/bootstrap)"
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Prefix for all resource names (must match infra/bootstrap)"
  type        = string
  default     = "retail"
}

variable "environment" {
  description = "Environment name, used in Name tags (e.g. retail-prod-public-rt)"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zones" {
  description = "Availability Zones to spread the subnets over (subnet N goes to AZ N)"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "public_subnet_cidrs" {
  description = "One per Availability Zone"
  type        = list(string)
  default     = ["10.0.0.0/24", "10.0.1.0/24"]
}

variable "private_subnet_cidrs" {
  description = "One per Availability Zone"
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24"]
}

variable "database_subnet_cidrs" {
  description = "One per Availability Zone (RDS needs at least 2 AZs)"
  type        = list(string)
  default     = ["10.0.20.0/24", "10.0.21.0/24"]
}

variable "image_tag" {
  description = "Container image tag to deploy — the pipeline passes the git commit SHA"
  type        = string
}

variable "domain_name" {
  description = "Optional, e.g. shop.yourname.c-loud.am. Empty = plain HTTP on the load balancer's own DNS name."
  type        = string
  default     = ""
}

variable "hosted_zone_id" {
  description = "Route53 hosted zone id that domain_name belongs to (required when domain_name is set)"
  type        = string
  default     = ""
}
