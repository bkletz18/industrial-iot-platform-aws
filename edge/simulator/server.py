"""Simulated plant: an OPC UA server exposing pumps, compressors and tanks."""
import asyncio
import os
import random

from asyncua import Server, ua

SITE = os.environ.get("SITE", "plant-a")
ASSETS = {"line1": ["pump1", "pump2", "compressor1"], "line2": ["pump3", "tank1"]}
BASELINE = {"Temperature": 70.0, "Pressure": 4.0, "Flow": 120.0, "Vibration": 2.0}
NOISE = {"Temperature": 0.8, "Pressure": 0.1, "Flow": 3.0, "Vibration": 0.2}


async def main():
    server = Server()
    await server.init()
    server.set_endpoint("opc.tcp://0.0.0.0:4840/plant/")
    server.set_server_name(f"{SITE} simulator")
    ns = await server.register_namespace("urn:iot-platform:plant")

    # Build the tree: plant -> line -> asset -> tag
    plant = await server.nodes.objects.add_object(ns, SITE)
    tags = []
    for line, assets in ASSETS.items():
        line_node = await plant.add_object(ns, line)
        for asset in assets:
            asset_node = await line_node.add_object(ns, asset)
            for name, value in BASELINE.items():
                tags.append((name, await asset_node.add_variable(ns, name, value)))

    async with server:
        print(f"OPC UA server for {SITE} running on opc.tcp://localhost:4840/plant/")
        while True:
            for name, var in tags:
                # A glitch leaves a non-Good status on the node; read it anyway.
                current = (await var.read_data_value(raise_on_bad_status=False)).Value.Value
                new = current + random.uniform(-NOISE[name], NOISE[name])
                new = new * 0.9 + BASELINE[name] * 0.1  # drift back toward normal

                status = ua.StatusCode(ua.StatusCodes.Good)
                if random.random() < 0.0002:  # a rare sensor glitch
                    status = ua.StatusCode(ua.StatusCodes.UncertainLastUsableValue)

                await var.write_value(
                    ua.DataValue(
                        Value=ua.Variant(round(new, 2), ua.VariantType.Double),
                        StatusCode=status,
                    )
                )
            await asyncio.sleep(1)


asyncio.run(main())