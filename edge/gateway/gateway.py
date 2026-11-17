"""Edge gateway: OPC UA -> AWS IoT Core, with a SQLite store-and-forward buffer."""
import asyncio
import json
import os
import sqlite3
import ssl
import time

import paho.mqtt.client as mqtt
from asyncua import Client

SITE = os.environ["SITE"]
THING_NAME = os.environ["THING_NAME"]
IOT_ENDPOINT = os.environ["IOT_ENDPOINT"]
CERT_DIR = os.environ.get("CERT_DIR", f"certs/{SITE}")
ROOT_CA = os.environ.get("ROOT_CA", "certs/AmazonRootCA1.pem")
OPCUA_URL = os.environ.get("OPCUA_URL", "opc.tcp://localhost:4840/plant/")
POLL_SECONDS = float(os.environ.get("POLL_SECONDS", "2"))
TOPIC_SITE = os.environ.get("TOPIC_SITE", SITE)  # only changed to test the IoT policy
BUFFER_DB = os.environ.get("BUFFER_DB", "buffer.db")

connected = False  # tracked by the MQTT callbacks


# --- Local store-and-forward buffer ---

def open_buffer():
    db = sqlite3.connect(BUFFER_DB)
    db.execute(
        "CREATE TABLE IF NOT EXISTS outbox ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT, topic TEXT, payload TEXT)"
    )
    db.commit()
    return db


def buffer(db, topic, payload):
    db.execute("INSERT INTO outbox (topic, payload) VALUES (?, ?)", (topic, payload))
    db.commit()


def backlog(db):
    return db.execute("SELECT COUNT(*) FROM outbox").fetchone()[0]


# --- MQTT ---

def on_connect(client, userdata, flags, reason_code, properties):
    global connected
    connected = not reason_code.is_failure
    print(f"MQTT connected: {reason_code}")


def on_disconnect(client, userdata, flags, reason_code, properties):
    global connected
    connected = False
    print(f"MQTT disconnected: {reason_code}")


def connect_mqtt():
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id=THING_NAME)
    client.tls_set(
        ca_certs=ROOT_CA,
        certfile=f"{CERT_DIR}/certificate.pem.crt",
        keyfile=f"{CERT_DIR}/private.pem.key",
        tls_version=ssl.PROTOCOL_TLS_CLIENT,
    )
    client.on_connect = on_connect
    client.on_disconnect = on_disconnect
    client.reconnect_delay_set(min_delay=1, max_delay=30)  # back off between retries
    client.connect_async(IOT_ENDPOINT, 8883, keepalive=30)  # don't crash if offline at start
    client.loop_start()
    return client


def send(client, topic, payload):
    """Publish and wait for AWS to acknowledge (QoS 1). True only if confirmed."""
    if not connected:
        return False
    info = client.publish(topic, payload, qos=1)
    try:
        info.wait_for_publish(timeout=5)
    except (RuntimeError, ValueError):
        return False
    return info.is_published()


def drain(client, db, limit=200):
    """Replay buffered messages oldest-first; stop at the first failure."""
    rows = db.execute(
        "SELECT id, topic, payload FROM outbox ORDER BY id LIMIT ?", (limit,)
    ).fetchall()
    replayed = 0
    for row_id, topic, payload in rows:
        if not send(client, topic, payload):
            break
        db.execute("DELETE FROM outbox WHERE id = ?", (row_id,))
        replayed += 1
    db.commit()
    return replayed


# --- OPC UA ---

def quality_of(status):
    if status.is_good():
        return "good"
    if status.is_uncertain():
        return "uncertain"
    return "bad"


async def discover_tags(opc):
    """Walk the OPC UA tree: plant -> line -> asset -> tag."""
    ns = await opc.get_namespace_index("urn:iot-platform:plant")
    plant = await opc.nodes.objects.get_child(f"{ns}:{SITE}")
    tags = []
    for line in await plant.get_children():
        line_name = (await line.read_browse_name()).Name
        for asset in await line.get_children():
            asset_name = (await asset.read_browse_name()).Name
            for var in await asset.get_children():
                tag_name = (await var.read_browse_name()).Name.lower()
                tags.append((line_name, asset_name, tag_name, var))
    print(f"Discovered {len(tags)} tags")
    return tags


async def main():
    db = open_buffer()
    mqtt_client = connect_mqtt()
    async with Client(url=OPCUA_URL) as opc:
        tags = await discover_tags(opc)
        while True:
            readings = {}  # one message per asset
            for line, asset, tag, var in tags:
                # Keep uncertain/bad readings and tag them with quality instead of crashing
                dv = await var.read_data_value(raise_on_bad_status=False)
                msg = readings.setdefault(
                    (line, asset),
                    {"asset": asset, "line": line, "quality": "good",
                     "source_ts": int(time.time() * 1000)},
                )
                msg[tag] = dv.Value.Value
                q = quality_of(dv.StatusCode)
                if q != "good":
                    msg["quality"] = q  # worst quality of the asset's tags wins

            # Replay the backlog first (keeps order), then send current readings.
            # While a backlog exists, new readings join the back of the queue.
            replayed = drain(mqtt_client, db) if connected else 0
            sent = buffered = 0
            for (line, asset), msg in readings.items():
                topic = f"plant/{TOPIC_SITE}/{line}/{asset}/telemetry"
                payload = json.dumps(msg)
                if backlog(db) == 0 and send(mqtt_client, topic, payload):
                    sent += 1
                else:
                    buffer(db, topic, payload)
                    buffered += 1

            print(f"[{SITE}] sent={sent} replayed={replayed} "
                  f"buffered={buffered} backlog={backlog(db)}")
            await asyncio.sleep(POLL_SECONDS)


asyncio.run(main())
