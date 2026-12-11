"""Links to a device: real Bluetooth (bleak) or the simulator. Same interface.

A link delivers raw notification bytes to a callback and writes raw bytes.
Every byte in either direction is written to the session log.
"""
from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path

from . import proto


class SessionLog:
    """One JSON line per event, so a test session can be analysed afterwards."""

    def __init__(self, directory: Path | None) -> None:
        self.t0 = time.monotonic()
        self.file = None
        if directory is not None:
            directory.mkdir(parents=True, exist_ok=True)
            self.path = directory / time.strftime("session-%Y%m%d-%H%M%S.jsonl")
            self.file = self.path.open("a", encoding="utf-8")

    def write(self, dev: str, what: str, data: bytes | str, note: str = "") -> None:
        t = time.monotonic() - self.t0
        hexs = data.hex(" ") if isinstance(data, (bytes, bytearray)) else data
        arrow = {"tx": "->", "rx": "<-", "raw": "<~", "note": "--"}.get(what, what)
        print(f"{t:8.3f} {dev:6} {arrow} {hexs}" + (f"   [{note}]" if note else ""))
        if self.file:
            self.file.write(json.dumps({"t": round(t, 4), "wall": time.time(), "dev": dev,
                                        "what": what, "data": hexs, "note": note}) + "\n")
            self.file.flush()


class BleLink:
    """A connected bleak client with one write and one notify characteristic."""

    def __init__(self, device, kind: str) -> None:
        self.device, self.kind = device, kind
        self.client = None
        self.on_data = lambda data: None

    async def open(self) -> None:
        from bleak import BleakClient
        self.client = BleakClient(self.device, timeout=15.0)
        await self.client.connect()
        if self.kind == proto.SLIDER:
            self.wchar, self.nchar = proto.SLIDER_WRITE, proto.SLIDER_NOTIFY
        else:
            self.wchar = self.nchar = proto.PONS_CHAR
        props = self.client.services.get_characteristic(self.wchar).properties
        # The vendor app always writes without response; fall back if the device does not offer it.
        self.with_response = "write-without-response" not in props
        await self.client.start_notify(self.nchar, lambda _c, data: self.on_data(bytes(data)))

    async def write(self, data: bytes) -> None:
        await self.client.write_gatt_char(self.wchar, data, response=self.with_response)

    async def close(self) -> None:
        if self.client and self.client.is_connected:
            await self.client.disconnect()


async def scan(seconds: float) -> list[tuple[object, object]]:
    """All advertising devices as (device, advertisement) pairs."""
    from bleak import BleakScanner
    found = await BleakScanner.discover(timeout=seconds, return_adv=True)
    return list(found.values())


async def find(kind: str, seconds: float = 8.0, address: str | None = None):
    """First device of this kind (or with this address). None if not seen."""
    for device, adv in await scan(seconds):
        name = adv.local_name or device.name
        if address:
            if device.address.lower() == address.lower():
                return device
        elif proto.kind_from_name(name) == kind:
            return device
    return None


class Mailbox:
    """Parsed frames from one device: wait for a reply, keep the rest visible."""

    def __init__(self, dev: str, kind: str, log: SessionLog) -> None:
        self.dev, self.kind, self.log = dev, kind, log
        self.parser = proto.SliderParser() if kind == proto.SLIDER else proto.PonsParser()
        self.waiters: list[tuple[tuple[str, ...], asyncio.Future]] = []
        self.seen: list[tuple[float, int | None, bytes]] = []

    def on_data(self, data: bytes) -> None:
        self.log.write(self.dev, "raw", data)
        for addr, body in self.parser.feed(data):
            shown = (f"{addr:02x} | " if addr is not None else "") + body.hex(" ")
            self.log.write(self.dev, "rx", shown, proto.describe(self.kind, addr, body))
            self.seen.append((time.monotonic(), addr, body))
            h = body.hex()
            for prefixes, fut in list(self.waiters):
                if not fut.done() and any(h.startswith(p) for p in prefixes):
                    fut.set_result((addr, body))
                    self.waiters.remove((prefixes, fut))
                    break

    def expect(self, *prefixes: str) -> asyncio.Future:
        fut = asyncio.get_running_loop().create_future()
        self.waiters.append((prefixes, fut))
        return fut
