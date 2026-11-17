import base64
import json
import os
import time

import boto3
from influxdb_client import InfluxDBClient, Point, WritePrecision
from influxdb_client.client.write_api import SYNCHRONOUS

_client = None  # reused across invocations while the Lambda stays warm


def get_client():
    """Fetch DB credentials from Secrets Manager once, then reuse the connection."""
    global _client
    if _client is None:
        secret = boto3.client("secretsmanager").get_secret_value(
            SecretId=os.environ["INFLUX_SECRET_ARN"]
        )
        creds = json.loads(secret["SecretString"])
        _client = InfluxDBClient(
            url=os.environ["INFLUX_URL"],
            username=creds["username"],
            password=creds["password"],
            org=creds["organization"],
            timeout=10_000,
        )
        _client.bucket_name = creds["bucket"]
    return _client


def lambda_handler(event, context):
    client = get_client()
    points = []
    messages = []

    for record in event["Records"]:
        msg = json.loads(base64.b64decode(record["kinesis"]["data"]))
        messages.append(msg)

        point = (
            Point("telemetry")
            .tag("site", msg.get("site", "unknown"))
            .tag("asset", msg.get("asset", "unknown"))
            .tag("quality", msg.get("quality", "unknown"))
            .time(msg.get("source_ts", msg["ingest_ts"]), WritePrecision.MS)
        )
        for field in ("temperature", "pressure", "flow", "vibration"):
            if field in msg:
                point = point.field(field, float(msg[field]))
        points.append(point)

    client.write_api(write_options=SYNCHRONOUS).write(
        bucket=client.bucket_name, record=points
    )

    # Latency = now minus when the sensor measured it (live data only, not replays)
    now_ms = int(time.time() * 1000)
    latencies = [
        now_ms - m["source_ts"] for m in messages
        if "source_ts" in m and now_ms - m["source_ts"] < 60_000
    ]
    print(json.dumps({
        "written": len(points),
        "latency_ms_avg": round(sum(latencies) / len(latencies)) if latencies else None,
        "latency_ms_max": max(latencies) if latencies else None,
    }))
    return {"written": len(points)}