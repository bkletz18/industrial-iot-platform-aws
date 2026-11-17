################################################################################
# Glue Data Catalog
################################################################################

resource "aws_glue_catalog_database" "telemetry" {
  # Glue/Athena names: lowercase letters, numbers, underscores
  name        = replace("${local.name_prefix}_telemetry", "-", "_")
  description = "IoT telemetry landed in the data lake by Firehose"
}

################################################################################
# Athena workgroup
################################################################################

resource "aws_athena_workgroup" "analytics" {
  name          = "${local.name_prefix}-analytics"
  force_destroy = true # lets terraform destroy remove saved query history

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 1073741824 # 1 GB guardrail on cost

    result_configuration {
      output_location = "s3://${module.athena_results_bucket.bucket_name}/results/"

      encryption_configuration {
        encryption_option = "SSE_KMS"
        kms_key_arn       = aws_kms_key.data.arn
      }
    }
  }
}

################################################################################
# Glue table over the Firehose output (JSON lines, partitioned by date)
################################################################################

resource "aws_glue_catalog_table" "telemetry" {
  name          = "telemetry"
  database_name = aws_glue_catalog_database.telemetry.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "classification" = "json"
    "EXTERNAL"       = "TRUE"

    # Partition projection: Athena computes partitions from the S3 layout,
    # so no crawler or MSCK REPAIR TABLE is needed as new days arrive.
    "projection.enabled"        = "true"
    "projection.year.type"      = "integer"
    "projection.year.range"     = "2024,2035"
    "projection.month.type"     = "integer"
    "projection.month.range"    = "1,12"
    "projection.month.digits"   = "2"
    "projection.day.type"       = "integer"
    "projection.day.range"      = "1,31"
    "projection.day.digits"     = "2"
    "storage.location.template" = "s3://${module.lake_bucket.bucket_name}/telemetry/year=$${year}/month=$${month}/day=$${day}/"
  }

  # Matches the Firehose prefix: telemetry/year=YYYY/month=MM/day=DD/
  partition_keys {
    name = "year"
    type = "string"
  }

  partition_keys {
    name = "month"
    type = "string"
  }

  partition_keys {
    name = "day"
    type = "string"
  }

  storage_descriptor {
    location      = "s3://${module.lake_bucket.bucket_name}/telemetry/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"

    ser_de_info {
      serialization_library = "org.openx.data.jsonserde.JsonSerDe"

      parameters = {
        "ignore.malformed.json" = "true"
      }
    }

    # --- Fields published by the edge gateway ---
    columns {
      name    = "temperature"
      type    = "double"
      comment = "Sensor temperature reading"
    }

    columns {
      name    = "pressure"
      type    = "double"
      comment = "Sensor pressure reading"
    }

    columns {
      name    = "quality"
      type    = "string"
      comment = "Reading quality flag from the gateway"
    }

    columns {
      name    = "line"
      type    = "string"
      comment = "Production line, from the OPC UA tree"
    }

    columns {
      name    = "asset"
      type    = "string"
      comment = "Asset name, from the OPC UA tree"
    }

    columns {
      name    = "flow"
      type    = "double"
      comment = "Sensor flow reading"
    }

    columns {
      name    = "vibration"
      type    = "double"
      comment = "Sensor vibration reading"
    }

    columns {
      name    = "source_ts"
      type    = "bigint"
      comment = "Gateway measurement time, epoch milliseconds"
    }

    # --- Fields added by the IoT rule SQL ---
    columns {
      name    = "site"
      type    = "string"
      comment = "Plant site, from topic(2)"
    }

    columns {
      name    = "ingest_ts"
      type    = "bigint"
      comment = "IoT Core receive time, epoch milliseconds (timestamp())"
    }
  }
}

################################################################################
# Saved queries
################################################################################

resource "aws_athena_named_query" "daily_averages_per_site" {
  name        = "${local.name_prefix}-daily-averages-per-site"
  description = "Average temperature and pressure per site per day"
  database    = aws_glue_catalog_database.telemetry.name
  workgroup   = aws_athena_workgroup.analytics.id

  query = <<-SQL
    SELECT
      site,
      year,
      month,
      day,
      ROUND(AVG(temperature), 2) AS avg_temperature,
      ROUND(AVG(pressure), 2)    AS avg_pressure,
      COUNT(*)                   AS reading_count
    FROM ${aws_glue_catalog_table.telemetry.name}
    GROUP BY site, year, month, day
    ORDER BY year DESC, month DESC, day DESC, site;
  SQL
}

resource "aws_athena_named_query" "readings_above_80" {
  name        = "${local.name_prefix}-readings-above-80"
  description = "Telemetry readings with temperature above 80"
  database    = aws_glue_catalog_database.telemetry.name
  workgroup   = aws_athena_workgroup.analytics.id

  query = <<-SQL
    SELECT
      site,
      line,
      asset,
      temperature,
      pressure,
      quality,
      from_unixtime(source_ts / 1000) AS measured_at
    FROM ${aws_glue_catalog_table.telemetry.name}
    WHERE temperature > 80
    ORDER BY source_ts DESC;
  SQL
}
