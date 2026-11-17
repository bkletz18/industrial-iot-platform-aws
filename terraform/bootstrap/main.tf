terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "tfstate" {
  #checkov:skip=CKV_AWS_18:State bucket access is limited to the admin and the CI role; access logging planned for production
  #checkov:skip=CKV_AWS_144:Single-region dev deployment; cross-region replication belongs to a separate multi-region DR design
  #checkov:skip=CKV2_AWS_62:No consumer for S3 event notifications on the state bucket
  #checkov:skip=CKV2_AWS_61:Every state version is kept on purpose for recovery; lifecycle expiry would delete history
  #checkov:skip=CKV_AWS_145:SSE-S3 (AES256) encryption; avoids a dependency on a KMS key created by the stack whose state it holds
  bucket = "iot-platform-tfstate-${data.aws_caller_identity.current.account_id}"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
