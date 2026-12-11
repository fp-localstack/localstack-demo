terraform {
  # 1.7+ is needed for mock_provider in `terraform test` (the unit layer).
  required_version = ">= 1.7.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    # Zips the Lambda source. Runs locally, so it needs no mocking in unit tests.
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }

  # Local state on purpose: the demo never touches a remote backend. State
  # lives in ./terraform.tfstate (gitignored).
}
