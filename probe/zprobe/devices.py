"""Slider and PONS as objects: guarded sends, replies, the handful of operations
the probe needs. Works on a BleLink or a SimLink."""
from __future__ import annotations

import asyncio

from . import proto
from .links import Mailbox, SessionLog

REPLY_TIMEOUT = 3.0     # the vendor app waits 3 s
SEND_GAP = 0.1          # and leaves 100 ms between queued commands


class Device:
    def __init__(self, name: str, kind: str, link, log: SessionLog, *,
                 max_pct: int = 30, allow_unknown: bool = False) -> None:
        self.name, self.kind, self.link, self.log = name, kind, link, log
        self.max_speed = proto.jog_speed(kind, max_pct)
        self.allow_unknown = allow_unknown
        self.box = Mailbox(name, kind, log)
        link.on_data = self.box.on_data
        self.moving: dict[int, int] = {}      # addr -> last direction, while jogging

    async def open(self) -> None:
        await self.link.open()
        self.log.write(self.name, "note", "connected, notifications on")

    async def close(self) -> None:
        await self.stop_all()
        await self.link.close()

    # ---- sending

    async def send(self, body: bytes, addr: int | None = None, note: str = "") -> None:
        if self.kind == proto.SLIDER and addr is None:
            addr = 0
        wire = proto.frame(self.kind, addr if self.kind == proto.SLIDER else None, body)
        proto.check(self.kind, wire, max_speed=self.max_speed, allow_unknown=self.allow_unknown)
        self.log.write(self.name, "tx", wire, note)
        await self.link.write(wire)

    async def ask(self, body: bytes, *prefixes: str, addr: int | None = None,
                  note: str = "", timeout: float = REPLY_TIMEOUT):
        """Send and wait for a frame whose body starts with one of the prefixes.
        Returns (addr, body) or None on timeout."""
        fut = self.box.expect(*prefixes)
        await self.send(body, addr, note)
        try:
            reply = await asyncio.wait_for(fut, timeout)
        except asyncio.TimeoutError:
            self.log.write(self.name, "note", f"no reply to '{note or body.hex()}' in {timeout} s")
            reply = None
        await asyncio.sleep(SEND_GAP)
        return reply

    async def wait_for(self, *prefixes: str, timeout: float):
        try:
            return await asyncio.wait_for(self.box.expect(*prefixes), timeout)
        except asyncio.TimeoutError:
            return None

    # ---- axes. axis: "slide" | "pan" on the slider, "tilt" on the PONS

    def addr_of(self, axis: str) -> int | None:
        if self.kind == proto.SLIDER:
            return {"slide": 1, "pan": 2}[axis]
        if axis != "tilt":
            raise ValueError("the PONS carries the tilt axis only")
        return None

    def stop_prefix(self, axis: str) -> str:
        return "03" if axis == "slide" else "02"

    async def jog(self, axis: str, direction: int, pct: float) -> None:
        addr = self.addr_of(axis)
        self.moving[addr or 0] = direction
        await self.send(proto.b_jog(direction, proto.jog_speed(self.kind, pct)), addr,
                        f"jog {axis} dir {direction} at {pct:.1f} %")

    async def stop(self, axis: str, direction: int = 1) -> bytes | None:
        """Stop the axis. Returns its 4-byte position, or None without a reply."""
        addr = self.addr_of(axis)
        self.moving.pop(addr or 0, None)
        reply = await self.ask(proto.b_stop(direction), self.stop_prefix(axis),
                               addr=addr, note=f"stop {axis} / read position")
        if reply and len(reply[1]) >= 5:
            return reply[1][1:5]
        return None

    async def stop_all(self) -> None:
        """Emergency stop for everything this object set moving. Never raises."""
        for addr, direction in list(self.moving.items()):
            try:
                await self.send(proto.b_stop(direction),
                                addr if self.kind == proto.SLIDER else None, "safety stop")
            except Exception as exc:  # noqa: BLE001 - the stop must not mask the cause
                print(f"!! could not send the safety stop to {self.name}: {exc}")
        self.moving.clear()

    @property
    def axes(self) -> list[str]:
        return ["slide", "pan"] if self.kind == proto.SLIDER else ["tilt"]

    # ---- queries (read-only)

    async def info(self) -> dict:
        out = {}
        r = await self.ask(proto.B_FW, "fe04", note="firmware version")
        if r and len(r[1]) >= 5:
            out["firmware"] = ".".join(str(int(f"{b:02x}")) if f"{b:02x}".isdigit() else f"{b:02x}"
                                       for b in r[1][2:5])
        r = await self.ask(proto.B_STATUS, "08", note="status")
        if r:
            out["status"] = r[1].hex()
        r = await self.ask(proto.B_SPEED_LEVEL, "fe07", note="speed level")
        if r:
            out["speed_level"] = r[1][2:4].hex()
        batt = proto.B_BATT_SLIDER if self.kind == proto.SLIDER else proto.B_BATT_PONS
        r = await self.ask(batt, batt.hex(), note="battery")
        if r:
            out["battery_raw"] = r[1][2:3].hex()
        if self.kind == proto.PONS:
            r = await self.ask(proto.B_PAN_DIRECTION, "400402", note="pan direction")
            if r:
                out["pan_direction"] = r[1][3:5].hex()
        return out
