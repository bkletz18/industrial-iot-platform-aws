import json
import os

import boto3
from influxdb_client import InfluxDBClient
from influxdb_client.domain.permission import Permission
from influxdb_client.domain.permission_resource import PermissionResource


def lambda_handler(event, context):
    sm = boto3.client("secretsmanager")
    creds = json.loads(
        sm.get_secret_value(SecretId=os.environ["INFLUX_SECRET_ARN"])["SecretString"]
    )

    with InfluxDBClient(
        url=os.environ["INFLUX_URL"],
        username=creds["username"],
        password=creds["password"],
        org=creds["organization"],
        timeout=10_000,
    ) as client:
        org = client.organizations_api().find_organizations(org=creds["organization"])[0]
        bucket = client.buckets_api().find_bucket_by_name(creds["bucket"])

        # Read-only access to the telemetry bucket, nothing else
        read_telemetry = Permission(
            action="read",
            resource=PermissionResource(type="buckets", id=bucket.id, org_id=org.id),
        )
        auth = client.authorizations_api().create_authorization(
            org_id=org.id, permissions=[read_telemetry]
        )

    sm.put_secret_value(
        SecretId=os.environ["GRAFANA_TOKEN_SECRET_ARN"], SecretString=auth.token
    )
    print("Created read-only Grafana token")
    return {"status": "ok"}