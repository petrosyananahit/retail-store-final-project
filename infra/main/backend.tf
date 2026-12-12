# Terraform state lives in the S3 bucket created by infra/bootstrap, not on a laptop,
# so the GitHub Actions pipeline and a person at a laptop always see the same state.
#
# The bucket name contains the account id, so it is passed at init time:
#   terraform init -backend-config="bucket=retail-tfstate-<ACCOUNT_ID>"
#
# use_lockfile = S3-native state locking: two applies can never run at the same time
# (no DynamoDB lock table needed since Terraform 1.10).

terraform {
  backend "s3" {
    key          = "main/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
