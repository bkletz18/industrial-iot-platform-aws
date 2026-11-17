resource "aws_kinesis_stream" "telemetry" {
  name             = "${local.name_prefix}-telemetry"
  shard_count      = 1
  retention_period = 24 # hours

  encryption_type = "KMS"
  kms_key_id      = aws_kms_key.data.arn

  stream_mode_details {
    stream_mode = "PROVISIONED"
  }
}

resource "aws_kinesis_firehose_delivery_stream" "lake" {
  name        = "${local.name_prefix}-lake"
  destination = "extended_s3"

  # Encrypts records while Firehose buffers them (source is DirectPut from the IoT rule)
  server_side_encryption {
    enabled  = true
    key_type = "CUSTOMER_MANAGED_CMK"
    key_arn  = aws_kms_key.data.arn
  }

  extended_s3_configuration {
    role_arn   = aws_iam_role.firehose.arn
    bucket_arn = module.lake_bucket.bucket_arn

    # Partitioned by date so Athena can query efficiently later
    prefix              = "telemetry/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/"
    error_output_prefix = "errors/!{firehose:error-output-type}/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/"

    buffering_size     = 5  # MB
    buffering_interval = 60 # seconds
  }
}

resource "aws_iot_topic_rule" "telemetry" {
  name        = replace("${local.name_prefix}_telemetry", "-", "_") # rule names allow letters, numbers, underscores only
  enabled     = true
  sql         = "SELECT *, topic(2) AS site, timestamp() AS ingest_ts FROM 'plant/+/+/+/telemetry'"
  sql_version = "2016-03-23"

  kinesis {
    role_arn      = aws_iam_role.iot_rule.arn
    stream_name   = aws_kinesis_stream.telemetry.name
    partition_key = "$${topic(2)}" # the site name keeps each plant's data in order
  }

  firehose {
    role_arn             = aws_iam_role.iot_rule.arn
    delivery_stream_name = aws_kinesis_firehose_delivery_stream.lake.name
    separator            = "\n"
  }

  # Without this, a failing action drops the message silently
  error_action {
    cloudwatch_logs {
      role_arn       = aws_iam_role.iot_rule.arn
      log_group_name = aws_cloudwatch_log_group.iot_rule_errors.name
    }
  }
}

resource "aws_cloudwatch_log_group" "iot_rule_errors" {
  #checkov:skip=CKV_AWS_158:Encrypted with the CloudWatch default key; CMK encryption needs a logs grant in the KMS key policy (planned)
  #checkov:skip=CKV_AWS_338:7-day retention keeps dev log storage cost low; production will retain for 1 year
  name              = "/aws/iot/${local.name_prefix}-telemetry-rule-errors"
  retention_in_days = 7
}
