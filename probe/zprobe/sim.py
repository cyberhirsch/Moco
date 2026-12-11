"""Simulated slider and PONS, for trying the probe without hardware.

It answers the way PROTOCOL.md says the app EXPECTS the devices to answer.
Where the real behaviour is unknown the simulator makes something up; those
places are marked GUESS. Passing against the simulator proves the probe is
self-consistent, not that the real device agrees.
"""
from __future__ import annotations

import asyncio
import time

from . import proto

STEPS_PER_SPEED_UNIT = 10     # GUESS: steps per second for a speed value of 1
REPLY_DELAY = 0.02
TRAVEL_TIME = 0.4             # GUESS: fixed time for back-to-start
RUN_TIME = 0.8                # GUESS: fixed run duration


class _Axis:
    def __init__(self, pos: int) -> None:
        self.pos, self.vel, self.t = pos, 0, time.monotonic()
        self.points: dict[int, tuple[int, bytes]] = {}   # index -> (speed, step)

    def settle(self) -> None:
        now = time.monotonic()
        self.pos = max(0, int(self.pos + self.vel * (now - self.t)))
        self.t = now

    @property
    def step(self) -> bytes:
        self.settle()
        return self.pos.to_bytes(4, "big")    # GUESS: unsigned big-endian


class SimLink:
    def __init__(self, kind: str) -> None:
        self.kind = kind
        self.on_data = lambda data: None
        self.axes = ({1: _Axis(600_000), 2: _Axis(90_000)} if kind == proto.SLIDER
                     else {None: _Axis(45_000)})
        self.tasks: set[asyncio.Task] = set()
        self.ignored: list[str] = []
        self.written: list[bytes] = []

    async def open(self) -> None:
        pass

    async def close(self) -> None:
        for t in self.tasks:
            t.cancel()

    # ---- replies

    def _reply(self, addr, body: bytes, delay: float = REPLY_DELAY) -> None:
        if self.kind == proto.SLIDER:
            wire = bytes([addr or 0]) + body + proto.TERMINATOR   # GUESS: addr 00 on device replies
        else:
            wire = body.ljust(proto.PONS_FRAME_LEN, b"\x00")
        asyncio.get_running_loop().call_later(delay, self.on_data, wire)

    def _later(self, coro) -> None:
        t = asyncio.ensure_future(coro)
        self.tasks.add(t)
        t.add_done_callback(self.tasks.discard)

    # ---- incoming

    async def write(self, wire: bytes) -> None:
        self.written.append(wire)
        if self.kind == proto.SLIDER:
            assert wire.endswith(proto.TERMINATOR), "slider frame without terminator"
            addr, body = wire[0], wire[1:-3]
        else:
            assert len(wire) == proto.PONS_FRAME_LEN, "PONS frame must be 12 bytes"
            addr, body = None, wire
        h = body.hex()
        axis = self.axes.get(addr)
        per_axis = axis is not None

        if per_axis and h.startswith("02"):                       # jog / stop
            axis.settle()
            speed = int.from_bytes(body[3:5], "big")
            if speed == 0:
                axis.vel = 0
                self._reply(addr, bytes([0x03 if addr == 1 else 0x02]) + axis.step)
            else:
                axis.vel = (1 if body[1] == 1 else -1) * speed * STEPS_PER_SPEED_UNIT
        elif per_axis and body[0] & 0xF0 == 0x10 and body[0] != 0x1F:   # create point
            index = body[0] & 0x0F
            axis.points[index] = (body[2] * 24, bytes(body[3:7]))
            self._reply(addr, bytes.fromhex("100100"))
        elif per_axis and h.startswith("03"):                     # read point
            speed, step = axis.points.get(body[1] - 1, (0, bytes(4)))
            self._reply(addr, bytes([0x03, body[1], 0x01]) + proto.be16(speed) + step)
        elif per_axis and h.startswith("0101"):                   # point speed
            self._reply(addr, bytes.fromhex("010100"))
        elif h.startswith("fe04"):
            self._reply(0, bytes.fromhex("fe04010405" if self.kind == proto.SLIDER else "fe04010002"))
        elif h.startswith("0800"):
            self._reply(0, bytes.fromhex("0800"))
        elif h.startswith("fe07"):
            self._reply(0, bytes.fromhex("fe070164"))
        elif h.startswith("fd02") or h.startswith("fe02"):
            self._reply(0, body[:2] + bytes([0x55]))
        elif h.startswith("400402"):
            self._reply(0, bytes.fromhex("40040201"))
        elif h.startswith("8001") or h.startswith("8006"):
            self._reply(0, body[:2])
        elif h.startswith("3007"):
            self._reply(0, bytes.fromhex("3001") + int(RUN_TIME * 1000).to_bytes(4, "big") + bytes(4))
        elif h.startswith("3001") or h.startswith("3002"):
            pass                                                   # mapping: no reply
        elif h.startswith("350400"):
            self._later(self._goto(0, bytes.fromhex("350100")))
        elif h.startswith("3501") or h.startswith("3502"):
            if body[2] in (1, 5):
                self._later(self._goto(max(self._count() - 1, 0), bytes.fromhex("1401"), RUN_TIME))
        elif h.startswith("00"):
            rest = body[0:3]                                       # 00 AA BB
            if rest == bytes(3):                                   # clean
                for a, ax in self.axes.items():
                    ax.points.clear()
                    self._reply(a, bytes([0x03 if a == 1 else 0x02]) + ax.step)
            else:                                                  # go to point AA
                self._later(self._goto(rest[1] - 1, None))
        else:
            self.ignored.append(wire.hex())

    def _count(self) -> int:
        return max((len(a.points) for a in self.axes.values()), default=0)

    async def _goto(self, index: int, done: bytes | None, seconds: float = TRAVEL_TIME) -> None:
        await asyncio.sleep(seconds)
        for ax in self.axes.values():
            if index in ax.points:
                ax.settle()
                ax.pos = int.from_bytes(ax.points[index][1], "big")
        if done:
            self._reply(0, done, 0)
