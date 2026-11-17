terraform {
  required_version = ">= 1.10"

  # The bucket name contains the AWS account ID, so it is supplied at init time:
  #   local: terraform init -backend-config=backend.hcl   (gitignored; copy backend.hcl.example)
  #   CI:    terraform init -backend-config="bucket=$TF_STATE_BUCKET"
  backend "s3" {
    key          = "iot-platform/dev/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.6"
    }
  }
}
