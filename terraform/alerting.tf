resource "aws_sns_topic" "alerts" {
  name              = "${local.name_prefix}-alerts"
  kms_master_key_id = aws_kms_key.data.id
}

resource "aws_sns_topic_subscription" "alert_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "archive_file" "alerter" {
  type        = "zip"
  source_dir  = "${path.root}/../lambdas/alerter"
  output_path = "${path.root}/../lambdas/alerter.zip"
}

resource "aws_cloudwatch_log_group" "alerter" {
  #checkov:skip=CKV_AWS_158:Encrypted with the CloudWatch default key; CMK encryption needs a logs grant in the KMS key policy (planned)
  #checkov:skip=CKV_AWS_338:7-day retention keeps dev log storage cost low; production will retain for 1 year
  name              = "/aws/lambda/${local.name_prefix}-alerter"
  retention_in_days = 7
}

resource "aws_lambda_function" "alerter" {
  #checkov:skip=CKV_AWS_272:Code signing is out of scope; code is deployed only through Terraform and CI
  #checkov:skip=CKV_AWS_115:Account Lambda concurrency quota is too low to allow any reserved concurrency; revisit after a quota increase
  #checkov:skip=CKV_AWS_50:X-Ray tracing not needed for a dev demo; CloudWatch logs cover debugging
  #checkov:skip=CKV_AWS_173:Environment variables hold only ARNs, URLs and thresholds (no secrets) and are encrypted with the AWS managed key
  #checkov:skip=CKV_AWS_116:Invoked synchronously by a Kinesis event source mapping; a function DLQ only applies to asynchronous invocations
  #checkov:skip=CKV_AWS_117:Uses only Kinesis and SNS public endpoints and no VPC resources, so a VPC adds cost without benefit
  function_name    = "${local.name_prefix}-alerter"
  role             = aws_iam_role.alerter.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.alerter.output_path
  source_code_hash = data.archive_file.alerter.output_base64sha256
  timeout          = 30

  environment {
    variables = {
      ALERT_TOPIC_ARN = aws_sns_topic.alerts.arn
      THRESHOLDS = jsonencode({
        temperature = { max = 80 }
        pressure    = { min = 1, max = 6 }
      })
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.alerter,
    aws_iam_role_policy_attachment.alerter_basic,
  ]
}

resource "aws_lambda_event_source_mapping" "alerter" {
  event_source_arn                   = aws_kinesis_stream.telemetry.arn
  function_name                      = aws_lambda_function.alerter.arn
  starting_position                  = "LATEST"
  batch_size                         = 100
  maximum_batching_window_in_seconds = 5

  # Lambda polls Kinesis with the function's role, so its permissions
  # (Kinesis read + KMS decrypt) must exist before the mapping is created
  depends_on = [aws_iam_role_policy.alerter]
}
