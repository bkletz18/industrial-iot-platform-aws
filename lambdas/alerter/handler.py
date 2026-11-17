import base64
import json
import os

import boto3

sns = boto3.client("sns")
THRESHOLDS = json.loads(os.environ["THRESHOLDS"])
TOPIC_ARN = os.environ["ALERT_TOPIC_ARN"]


def check(msg):
    """Return a list of problems found in one reading."""
    problems = []
    for field, limits in THRESHOLDS.items():
        if field not in msg:
            continue
        value = float(msg[field])
        if "max" in limits and value > limits["max"]:
            problems.append(f"{field} {value} above max {limits['max']}")
        if "min" in limits and value < limits["min"]:
            problems.append(f"{field} {value} below min {limits['min']}")
    if msg.get("quality", "good") != "good":
        problems.append(f"sensor quality is '{msg['quality']}'")
    return problems


def lambda_handler(event, context):
    alerts = []
    for record in event["Records"]:
        msg = json.loads(base64.b64decode(record["kinesis"]["data"]))
        for problem in check(msg):
            alerts.append(f"[{msg.get('site')}/{msg.get('asset')}] {problem}")

    # One summary per batch, so a bad minute sends one email, not hundreds
    if alerts:
        sns.publish(
            TopicArn=TOPIC_ARN,
            Subject=f"Plant alert: {len(alerts)} issue(s)",
            Message="\n".join(alerts),
        )
    print(f"Checked {len(event['Records'])} readings, {len(alerts)} alerts")
    return {"alerts": len(alerts)}