data "archive_file" "influx_writer" {
  type        = "zip"
  source_dir  = "${path.root}/../lambdas/influx_writer/build"
  output_path = "${path.root}/../lambdas/influx_writer.zip"
}

resource "aws_cloudwatch_log_group" "influx_writer" {
  #checkov:skip=CKV_AWS_158:Encrypted with the CloudWatch default key; CMK encryption needs a logs grant in the KMS key policy (planned)
  #checkov:skip=CKV_AWS_338:7-day retention keeps dev log storage cost low; production will retain for 1 year
  name              = "/aws/lambda/${local.name_prefix}-influx-writer"
  retention_in_days = 7
}

resource "aws_lambda_function" "influx_writer" {
  #checkov:skip=CKV_AWS_272:Code signing is out of scope; code is deployed only through Terraform and CI
  #checkov:skip=CKV_AWS_115:Account Lambda concurrency quota is too low to allow any reserved concurrency; revisit after a quota increase
  #checkov:skip=CKV_AWS_50:X-Ray tracing not needed for a dev demo; CloudWatch logs cover debugging
  #checkov:skip=CKV_AWS_173:Environment variables hold only ARNs, URLs and thresholds (no secrets) and are encrypted with the AWS managed key
  #checkov:skip=CKV_AWS_116:Invoked synchronously by a Kinesis event source mapping; a function DLQ only applies to asynchronous invocations
  function_name    = "${local.name_prefix}-influx-writer"
  role             = aws_iam_role.influx_writer.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.influx_writer.output_path
  source_code_hash = data.archive_file.influx_writer.output_base64sha256
  timeout          = 30
  memory_size      = 256

  vpc_config {
    subnet_ids         = module.vpc.private_subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  environment {
    variables = {
      INFLUX_URL        = "https://${aws_timestreaminfluxdb_db_instance.telemetry.endpoint}:8086"
      INFLUX_SECRET_ARN = aws_timestreaminfluxdb_db_instance.telemetry.influx_auth_parameters_secret_arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.influx_writer,
    aws_iam_role_policy_attachment.influx_writer_vpc,
  ]
}

resource "aws_lambda_event_source_mapping" "influx_writer" {
  event_source_arn                   = aws_kinesis_stream.telemetry.arn
  function_name                      = aws_lambda_function.influx_writer.arn
  starting_position                  = "LATEST"
  batch_size                         = 100
  maximum_batching_window_in_seconds = 5

  # Lambda polls Kinesis with the function's role, so its permissions
  # (Kinesis read + KMS decrypt) must exist before the mapping is created
  depends_on = [aws_iam_role_policy.influx_writer]
}
