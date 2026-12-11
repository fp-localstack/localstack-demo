# The provider block is environment-agnostic. Every LocalStack-specific setting
# is driven by var.localstack_endpoint, which is only set in localstack.tfvars.
#
#   terraform apply -var-file=localstack.tfvars   -> LocalStack
#   terraform apply                               -> real AWS
#
# Endpoints are pinned in config rather than injected by the tflocal wrapper,
# so nothing rewrites files at runtime and every run is identical.
locals {
  local = var.localstack_endpoint != null
}

provider "aws" {
  region = var.region

  s3_use_path_style           = local.local
  skip_credentials_validation = local.local
  skip_requesting_account_id  = local.local
  skip_metadata_api_check     = local.local

  # null leaves the provider's default (real AWS) endpoint in place.
  endpoints {
    apigateway = var.localstack_endpoint
    dynamodb   = var.localstack_endpoint
    iam        = var.localstack_endpoint
    lambda     = var.localstack_endpoint
    logs       = var.localstack_endpoint
    s3         = var.localstack_endpoint
    sqs        = var.localstack_endpoint
    sts        = var.localstack_endpoint
  }
}
