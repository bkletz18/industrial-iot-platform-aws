variable "bucket_name" {
  description = "Name of the S3 bucket"
  type        = string
}

variable "kms_key_arn" {
  type        = string
  description = "ARN of the KMS key to use for server-side encryption"
}

variable "versioning_enabled" {
  type        = bool
  description = "Enable versioning for the S3 bucket"
  default     = true
}

# Default false: terraform destroy fails on a non-empty bucket, protecting
# production data. Dev environments opt in so teardown is a single command.
variable "force_destroy" {
  type        = bool
  description = "Delete all objects and versions when the bucket is destroyed"
  default     = false
}

variable "glacier_transition_days" {
  type        = number
  description = "Days after which objects move to S3 Glacier Flexible Retrieval"
  default     = 90
}
