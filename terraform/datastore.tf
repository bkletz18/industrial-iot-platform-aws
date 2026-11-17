# Private subnets have no internet route, so Lambdas reach Secrets Manager
# through this interface endpoint and InfluxDB directly inside the VPC
resource "aws_security_group" "lambda" {
  name        = "${local.name_prefix}-lambda"
  description = "Lambda functions that connect to InfluxDB"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_vpc_security_group_egress_rule" "lambda_to_any" {
  description       = "Lambdas to AWS APIs, VPC endpoints and InfluxDB"
  security_group_id = aws_security_group.lambda.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "influxdb" {
  #checkov:skip=CKV2_AWS_5:False positive - attached through vpc_security_group_ids on aws_timestreaminfluxdb_db_instance.telemetry, which Checkov does not recognise
  name        = "${local.name_prefix}-influxdb"
  description = "Security group for InfluxDB"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_security_group" "endpoints" {
  name        = "${local.name_prefix}-endpoints"
  description = "Interface VPC endpoints (Secrets Manager)"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_vpc_endpoint" "secrets_manager" {
  vpc_id              = module.vpc.vpc_id
  service_name        = "com.amazonaws.${var.aws_region}.secretsmanager"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = module.vpc.private_subnet_ids
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true
}

resource "random_password" "influxdb" {
  length  = 24
  special = false
}

resource "aws_timestreaminfluxdb_db_instance" "telemetry" {
  name                   = "${local.name_prefix}-influx"
  db_instance_type       = "db.influx.medium"
  db_storage_type        = "InfluxIOIncludedT1"
  allocated_storage      = 20
  publicly_accessible    = false
  vpc_subnet_ids         = module.vpc.private_subnet_ids
  vpc_security_group_ids = [aws_security_group.influxdb.id]

  username     = "admin"
  password     = random_password.influxdb.result
  organization = "iot-platform"
  bucket       = "telemetry"
}

resource "aws_vpc_security_group_ingress_rule" "influxdb_from_lambda" {
  description                  = "InfluxDB API from the writer and setup Lambdas"
  security_group_id            = aws_security_group.influxdb.id
  ip_protocol                  = "tcp"
  from_port                    = 8086
  to_port                      = 8086
  referenced_security_group_id = aws_security_group.lambda.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_lambda" {
  description                  = "HTTPS to VPC interface endpoints from Lambdas"
  security_group_id            = aws_security_group.endpoints.id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.lambda.id
}
