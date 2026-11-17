output "iot_endpoint" {
  description = "AWS IoT Core data endpoint; set as IOT_ENDPOINT in edge/.env"
  value       = data.aws_iot_endpoint.data.endpoint_address
}

output "gateway_thing_names" {
  description = "IoT thing name per plant; each gateway connects with this client ID"
  value       = { for plant, thing in aws_iot_thing.gateway : plant => thing.name }
}

output "grafana_url" {
  description = "Grafana UI (reachable only from my_ip_cidr)"
  value       = "http://${aws_lb.grafana.dns_name}"
}

output "grafana_admin_password" {
  description = "Grafana admin password (user: admin)"
  value       = random_password.grafana_admin.result
  sensitive   = true
}

output "lake_bucket_name" {
  description = "S3 data lake bucket that Firehose writes raw telemetry to"
  value       = module.lake_bucket.bucket_name
}

output "athena_workgroup_name" {
  description = "Athena workgroup for querying the lake"
  value       = aws_athena_workgroup.analytics.name
}

output "glue_database_name" {
  description = "Glue database holding the telemetry table"
  value       = aws_glue_catalog_database.telemetry.name
}

output "athena_results_bucket_name" {
  description = "S3 bucket for Athena query results"
  value       = module.athena_results_bucket.bucket_name
}

output "data_kms_key_arn" {
  description = "KMS key that encrypts the data path"
  value       = aws_kms_key.data.arn
}

output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "Public subnets (ALB and Grafana task)"
  value       = module.vpc.public_subnet_ids
}

output "private_subnet_ids" {
  description = "Private subnets (InfluxDB, Lambdas, VPC endpoints)"
  value       = module.vpc.private_subnet_ids
}
