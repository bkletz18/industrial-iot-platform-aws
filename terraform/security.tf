################################################################################
# Security: KMS key and IAM roles
#
# Each role section follows the same order:
#   1. Trust policy   - WHO can assume the role   (<service>_assume)
#   2. Role
#   3. Managed policy attachments (if any)
#   4. Permissions    - WHAT the role can do      (<role>)
#   5. Inline role policy
#
# Lambda roles share one trust policy (lambda_assume), defined once below.
#
# Sections are ordered by data flow:
#   IoT rule -> Kinesis -> (Firehose -> S3 lake) / (Influx writer, Alerter)
################################################################################

################################################################################
# KMS
################################################################################

resource "aws_kms_key" "data" {
  #checkov:skip=CKV2_AWS_64:Default key policy (account root + IAM) is used; an explicit policy is planned together with CloudWatch Logs encryption, which needs a logs service grant
  description             = "${local.name_prefix} data encryption key"
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

resource "aws_kms_alias" "data" {
  name          = "alias/${local.name_prefix}-data"
  target_key_id = aws_kms_key.data.key_id
}

################################################################################
# IoT rule: routes device telemetry into Kinesis and Firehose
################################################################################

data "aws_iam_policy_document" "iot_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["iot.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "iot_rule" {
  name               = "${local.name_prefix}-iot-rule"
  assume_role_policy = data.aws_iam_policy_document.iot_assume.json
}

data "aws_iam_policy_document" "iot_rule" {
  statement {
    sid       = "WriteToKinesis"
    actions   = ["kinesis:PutRecord"]
    resources = [aws_kinesis_stream.telemetry.arn]
  }

  statement {
    sid       = "WriteToFirehose"
    actions   = ["firehose:PutRecord", "firehose:PutRecordBatch"]
    resources = [aws_kinesis_firehose_delivery_stream.lake.arn]
  }

  statement {
    sid = "EncryptStream"
    # Firehose with a customer-managed key also checks the caller can use the key;
    # with GenerateDataKey alone, most Firehose puts fail with InvalidKMSResourceException
    actions   = ["kms:GenerateDataKey*", "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:DescribeKey"]
    resources = [aws_kms_key.data.arn]
  }

  statement {
    sid       = "LogRuleErrors"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.iot_rule_errors.arn}:*"]
  }
}

resource "aws_iam_role_policy" "iot_rule" {
  name   = "${local.name_prefix}-iot-rule"
  role   = aws_iam_role.iot_rule.id
  policy = data.aws_iam_policy_document.iot_rule.json
}

################################################################################
# Firehose: delivers raw telemetry to the S3 lake
################################################################################

data "aws_iam_policy_document" "firehose_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "firehose" {
  name               = "${local.name_prefix}-firehose"
  assume_role_policy = data.aws_iam_policy_document.firehose_assume.json
}

data "aws_iam_policy_document" "firehose" {
  statement {
    sid       = "WriteToLake"
    actions   = ["s3:PutObject"]
    resources = ["${module.lake_bucket.bucket_arn}/*"]
  }

  statement {
    sid       = "UseDataKey"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [aws_kms_key.data.arn]
  }

  # Scoped to Firehose's own log group instead of "*"
  statement {
    sid = "WriteLogs"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/kinesisfirehose/${local.name_prefix}-lake:*",
    ]
  }
}

resource "aws_iam_role_policy" "firehose" {
  name   = "${local.name_prefix}-firehose"
  role   = aws_iam_role.firehose.id
  policy = data.aws_iam_policy_document.firehose.json
}

################################################################################
# Lambda trust policy, shared by every Lambda role
################################################################################

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

################################################################################
# Influx writer (Lambda): Kinesis -> Timestream for InfluxDB
# Also used by the one-shot setup Lambda that creates Grafana's read-only token
################################################################################

resource "aws_iam_role" "influx_writer" {
  name               = "${local.name_prefix}-influx-writer"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy_attachment" "influx_writer_vpc" {
  role       = aws_iam_role.influx_writer.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

data "aws_iam_policy_document" "influx_writer" {
  statement {
    sid = "ReadKinesis"
    actions = [
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:ListShards",
    ]
    resources = [aws_kinesis_stream.telemetry.arn]
  }

  statement {
    sid       = "ListStreams"
    actions   = ["kinesis:ListStreams"]
    resources = ["*"]
  }

  statement {
    sid       = "DecryptStream"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.data.arn]
  }

  statement {
    sid       = "ReadInfluxCredentials"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_timestreaminfluxdb_db_instance.telemetry.influx_auth_parameters_secret_arn]
  }

  # The setup Lambda stores Grafana's read-only InfluxDB token here
  statement {
    sid       = "WriteGrafanaToken"
    actions   = ["secretsmanager:PutSecretValue"]
    resources = [aws_secretsmanager_secret.grafana_influx_token.arn]
  }
}

resource "aws_iam_role_policy" "influx_writer" {
  name   = "${local.name_prefix}-influx-writer"
  role   = aws_iam_role.influx_writer.id
  policy = data.aws_iam_policy_document.influx_writer.json
}

################################################################################
# Alerter (Lambda): Kinesis -> threshold checks -> SNS
################################################################################

resource "aws_iam_role" "alerter" {
  name               = "${local.name_prefix}-alerter"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# CloudWatch Logs (CreateLogGroup/CreateLogStream/PutLogEvents)
resource "aws_iam_role_policy_attachment" "alerter_basic" {
  role       = aws_iam_role.alerter.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "alerter" {
  statement {
    sid = "ReadKinesis"
    actions = [
      "kinesis:GetRecords",
      "kinesis:GetShardIterator",
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:ListShards",
    ]
    resources = [aws_kinesis_stream.telemetry.arn]
  }

  # ListStreams cannot be scoped to a single stream ARN
  statement {
    sid       = "ListStreams"
    actions   = ["kinesis:ListStreams"]
    resources = ["*"]
  }

  statement {
    sid       = "PublishAlerts"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }

  # Decrypt: read records from the encrypted stream
  # GenerateDataKey + Decrypt: publish to the encrypted SNS topic
  statement {
    sid       = "UseDataKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.data.arn]
  }
}

resource "aws_iam_role_policy" "alerter" {
  name   = "${local.name_prefix}-alerter"
  role   = aws_iam_role.alerter.id
  policy = data.aws_iam_policy_document.alerter.json
}

################################################################################
# ECS task execution (Grafana)
################################################################################

# WHO: only ECS tasks can assume this role
data "aws_iam_policy_document" "ecs_execution_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ecs_execution" {
  name               = "${local.name_prefix}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_execution_assume.json
}

# AWS managed policy: pull images, write container logs
resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# WHAT: read the Grafana admin password and InfluxDB token at container start
data "aws_iam_policy_document" "ecs_execution" {
  statement {
    sid     = "ReadGrafanaSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_secretsmanager_secret.grafana_admin.arn,
      aws_secretsmanager_secret.grafana_influx_token.arn,
    ]
  }
}

resource "aws_iam_role_policy" "ecs_execution" {
  name   = "${local.name_prefix}-ecs-execution"
  role   = aws_iam_role.ecs_execution.id
  policy = data.aws_iam_policy_document.ecs_execution.json
}
