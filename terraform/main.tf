data "aws_caller_identity" "current" {}

module "lake_bucket" {
  source = "./modules/secure-bucket"

  bucket_name        = local.lake_bucket_name
  versioning_enabled = true
  kms_key_arn        = aws_kms_key.data.arn
  force_destroy      = var.force_destroy_buckets
}

module "athena_results_bucket" {
  source = "./modules/secure-bucket"

  bucket_name   = "${local.name_prefix}-athena-results-${data.aws_caller_identity.current.account_id}"
  kms_key_arn   = aws_kms_key.data.arn
  force_destroy = var.force_destroy_buckets
}

data "aws_availability_zones" "available" {
  #checkov:skip=CKV_AWS_394:Result is sliced to var.az_count zones, so a newly added AZ cannot expand the deployment
  state = "available"
}

module "vpc" {
  source = "./modules/vpc"

  name_prefix = local.name_prefix
  vpc_cidr    = var.vpc_cidr
  azs         = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}
