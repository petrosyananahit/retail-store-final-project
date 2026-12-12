variable "aws_region" {
  description = "AWS region for everything"
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Prefix for all resource names"
  type        = string
  default     = "retail"
}

variable "github_repo" {
  description = "owner/repo allowed to assume the GitHub Actions roles"
  type        = string
  default     = "petrosyananahit/retail-store-final-project"
}

variable "subdomain" {
  description = "Subdomain delegated to this project from the parent zone. Empty = no hosted zone."
  type        = string
  default     = "anahit.c-loud.am"
}

variable "create_github_oidc_provider" {
  description = "Set false if the account already has the token.actions.githubusercontent.com OIDC provider"
  type        = bool
  default     = true
}
