locals {
  # "iot-platform" + "dev" -> "iot-platform-dev"
  name_prefix = "${var.project}-${var.environment}"

  # "iot-platform-dev" + "lake" + account ID -> "iot-platform-dev-lake-123456789012"
  lake_bucket_name = "${local.name_prefix}-lake-${data.aws_caller_identity.current.account_id}"
}