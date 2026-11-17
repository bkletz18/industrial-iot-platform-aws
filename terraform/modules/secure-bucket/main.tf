resource "aws_s3_bucket" "secure" {
  #checkov:skip=CKV_AWS_18:Access logging needs a separate log bucket; not justified for a dev demo, planned for production
  #checkov:skip=CKV_AWS_144:Single-region dev deployment; cross-region replication belongs to a separate multi-region DR design
  #checkov:skip=CKV2_AWS_62:No consumer for S3 event notifications; Athena reads the data on demand
  bucket        = var.bucket_name
  force_destroy = var.force_destroy
  tags = {
    Name = var.bucket_name
  }
}

resource "aws_s3_bucket_versioning" "secure" {
  bucket = aws_s3_bucket.secure.id
  versioning_configuration {
    status = var.versioning_enabled ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "secure" {
  bucket = aws_s3_bucket.secure.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "secure" {
  bucket = aws_s3_bucket.secure.id

  rule {
    id     = "archive-to-glacier"
    status = "Enabled"

    filter {} # applies to every object in the bucket

    transition {
      days          = var.glacier_transition_days
      storage_class = "GLACIER"
    }

    # Old versions (versioning is on) follow the same schedule
    noncurrent_version_transition {
      noncurrent_days = var.glacier_transition_days
      storage_class   = "GLACIER"
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

resource "aws_s3_bucket_public_access_block" "secure" {
  bucket = aws_s3_bucket.secure.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
