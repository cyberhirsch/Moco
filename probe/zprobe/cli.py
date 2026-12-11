"""Command line for the hardware probe. See ../README.md for the test-day order."""
from __future__ import annotations

import argparse
import asyncio
import math
import sys
import time
from pathlib import Path

from . import proto
from .devices import Device
from .links import BleLink, SessionLog, find, scan

LOG_DIR = Path(__file__).resolve().parent.parent / "logs"
AXIS_DEVICE = {"slide": proto.SLIDER, "pan": proto.SLIDER, "tilt": proto.PONS}
AXIS_CODE = {"slide": 1, "pan": 3, "tilt": 4}


def confirm(args, text: str) -> None:
    if args.sim or args.yes:
        return
    if input(f"{text}\nType yes to continue: ").strip().lower() != "yes":
        sys.exit("Cancelled.")


class Rig:
    """The devices a command asked for, connected, and closed again afterwards."""

    def __init__(self, args, kinds: list[str]) -> None:
        self.args, self.kinds = args, kinds
        self.log = SessionLog(None if args.sim else LOG_DIR)
        self.dev: dict[str, Device] = {}

    async def __aenter__(self) -> "Rig":
        for kind in self.kinds:
            if self.args.sim:
                from .sim import SimLink
                link = SimLink(kind)
            else:
                address = getattr(self.args, f"{kind}_addr")
                self.log.write(kind, "note", "scanning ...")
                found = await find(kind, self.args.scan_seconds, address)
                if found is None:
                    await self.__aexit__(None, None, None)
                    sys.exit(f"No {kind} found. Is it switched on, and not connected to the Zeapon app?")
                link = BleLink(found, kind)
            d = Device(kind, kind, link, self.log, max_pct=self.args.max_pct,
                       allow_unknown=self.args.allow_unknown)
            await d.open()
            self.dev[kind] = d
        return self

    async def __aexit__(self, *exc) -> None:
        for d in self.dev.values():
            try:
                await d.close()
            except Exception as e:  # noqa: BLE001
                print(f"!! closing {d.name}: {e}")

    def of(self, axis: str) -> Device:
        return self.dev[AXIS_DEVICE[axis]]

    @property
    def axes(self) -> list[str]:
        return [a for d in self.dev.values() for a in d.axes]

    def o(self, kind: str) -> bytes:
        """Suffix of linkage commands: the OTHER device's axis codes; 03 when alone."""
        if len(self.dev) == 1:
            return bytes([0x03])
        return bytes([0x04]) if kind == proto.SLIDER else bytes([0x01, 0x03])

    def note(self, text: str) -> None:
        self.log.write("probe", "note", text)


def kinds_for(args) -> list[str]:
    return {"slider": [proto.SLIDER], "pons": [proto.PONS],
            "both": [proto.SLIDER, proto.PONS]}[args.dev]


# ---------------------------------------------------------------- commands

async def cmd_scan(args) -> None:
    print(f"Scanning {args.seconds} s ...")
    rows = await scan(args.seconds)
    rows.sort(key=lambda r: -(r[1].rssi or -999))
    for device, adv in rows:
        name = adv.local_name or device.name or ""
        kind = proto.kind_from_name(name)
        if not (args.all or kind or "ZP-" in name or "PONS" in name or "eapon" in name):
            continue
        print(f"\n{name or '(no name)'}   kind={kind or '?'}   rssi={adv.rssi}")
        print(f"  address      {device.address}")
        print(f"  services     {adv.service_uuids}")
        for company, data in adv.manufacturer_data.items():
            print(f"  manufacturer {company:#06x}: {data.hex(' ')}")
        for uuid, data in adv.service_data.items():
            print(f"  service data {uuid}: {data.hex(' ')}")
    print("\nDone. Zeapon devices are those with kind=slider or kind=pons.")


async def cmd_gatt(args) -> None:
    from bleak import BleakClient
    for kind in kinds_for(args):
        found = await find(kind, args.scan_seconds, getattr(args, f"{kind}_addr"))
        if found is None:
            print(f"No {kind} found.")
            continue
        async with BleakClient(found, timeout=15.0) as client:
            print(f"\n== {kind}: {found.name}  {found.address}")
            for service in client.services:
                print(f"service {service.uuid}")
                for ch in service.characteristics:
                    print(f"  char {ch.uuid}  {','.join(ch.properties)}")
                    for desc in ch.descriptors:
                        print(f"    desc {desc.uuid}")
    print("\nExpected: slider service 00000001-1212-... with f001 (write) and f004 (notify);"
          "\n          PONS service 0000f001-1212-... with ff02 (write + notify).")


async def cmd_info(args) -> None:
    async with Rig(args, kinds_for(args)) as rig:
        for d in rig.dev.values():
            print(f"\n{d.name}: {await d.info()}")


async def cmd_listen(args) -> None:
    async with Rig(args, kinds_for(args)) as rig:
        rig.note(f"listening {args.seconds} s: press buttons and turn knobs on the devices now")
        await asyncio.sleep(args.seconds)


async def cmd_pos(args) -> None:
    async with Rig(args, kinds_for(args)) as rig:
        for axis in rig.axes:
            step = await rig.of(axis).stop(axis)
            print(f"{axis:6} {proto.describe_step(step) if step else 'no reply'}")


async def _jog_once(rig: Rig, args) -> tuple[bytes | None, bytes | None]:
    d = rig.of(args.axis)
    before = await d.stop(args.axis, args.dir)
    await d.jog(args.axis, args.dir, args.pct)
    end = time.monotonic() + args.ms / 1000
    while time.monotonic() < end:
        left = end - time.monotonic()
        if args.repeat_ms:
            await asyncio.sleep(min(args.repeat_ms / 1000, left))
            if time.monotonic() < end:
                await d.jog(args.axis, args.dir, args.pct)
        else:
            await asyncio.sleep(left)
    after = await d.stop(args.axis, args.dir)
    return before, after


def _delta(before: bytes | None, after: bytes | None) -> None:
    if not before or not after:
        print("No position reply, so no difference to show.")
        return
    for order in ("big", "little"):
        a = int.from_bytes(before, order, signed=True)
        b = int.from_bytes(after, order, signed=True)
        print(f"  read as {order:6}-endian: {a} -> {b}   difference {b - a}")


async def cmd_jog(args) -> None:
    confirm(args, f"The {args.axis} axis will MOVE for {args.ms} ms at {args.pct} %, direction {args.dir}. "
                  "Keep the path clear and a hand on the power switch.")
    async with Rig(args, [AXIS_DEVICE[args.axis]]) as rig:
        before, after = await _jog_once(rig, args)
        print(f"\n{args.axis}: before {before.hex() if before else '-'}  after {after.hex() if after else '-'}")
        _delta(before, after)


async def cmd_calib(args) -> None:
    unit = "mm" if args.axis == "slide" else "degrees"
    confirm(args, f"Calibration: mark the current {args.axis} position. The axis will MOVE "
                  f"for {args.ms} ms at {args.pct} %. Then you measure how far it went.")
    async with Rig(args, [AXIS_DEVICE[args.axis]]) as rig:
        before, after = await _jog_once(rig, args)
        _delta(before, after)
        if not before or not after or args.sim:
            return
        text = input(f"Measured travel in {unit} (empty to skip): ").strip().replace(",", ".")
        if text:
            travel = float(text)
            for order in ("big", "little"):
                diff = (int.from_bytes(after, order, signed=True)
                        - int.from_bytes(before, order, signed=True))
                rig.note(f"calibration {args.axis}: {abs(diff) / travel:.2f} steps per {unit} "
                         f"({order}-endian), speed value {proto.jog_speed(rig.of(args.axis).kind, args.pct)} "
                         f"gave {travel / (args.ms / 1000):.2f} {unit}/s")


async def cmd_point(args) -> None:
    async with Rig(args, kinds_for(args)) as rig:
        linked = len(rig.dev) == 2
        if args.action == "read":
            for axis in rig.axes:
                d = rig.of(axis)
                for i in range(6):
                    await d.ask(proto.b_read_point(i), f"03{i + 1:02x}", addr=d.addr_of(axis),
                                note=f"read {axis} point {i + 1}")
        elif args.action == "set":
            i = args.index - 1
            steps = {}
            for axis in rig.axes:
                steps[axis] = await rig.of(axis).stop(axis)
                if steps[axis] is None:
                    sys.exit(f"No position from {axis}; point not created.")
            for axis in rig.axes:
                d = rig.of(axis)
                r = await d.ask(proto.b_create_point(i, steps[axis], args.pct), "10",
                                addr=d.addr_of(axis), note=f"create {axis} point {args.index}")
                print(f"{axis}: {'ok' if r and r[1].hex().startswith('1001') else 'NOT confirmed'}")
            if linked:      # each device learns the other device's keyframe
                for axis in rig.axes:
                    for d in rig.dev.values():
                        if d is not rig.of(axis):
                            await d.send(proto.b_map_point(AXIS_CODE[axis], i, steps[axis], args.pct),
                                         note=f"map {axis} point {args.index} to {d.name}")
                            await asyncio.sleep(0.1)
        elif args.action == "clean":
            confirm(args, "This DELETES all stored points on the connected devices.")
            for d in rig.dev.values():
                await d.ask(proto.b_clean_points(), "03", "02", note="clean points")
                await asyncio.sleep(0.5)
        elif args.action == "goto":
            confirm(args, f"All axes will MOVE to point {args.index}.")
            for d in rig.dev.values():
                await d.send(proto.b_goto_point(args.index, args.other), note=f"go to point {args.index}")
            await asyncio.sleep(args.wait)
        elif args.action == "speed":
            for axis in rig.axes:
                d = rig.of(axis)
                await d.ask(proto.b_point_speed(args.pct), "01", addr=d.addr_of(axis),
                            note=f"{axis} point speed {args.pct} %")
            if linked:
                for axis in rig.axes:
                    for d in rig.dev.values():
                        if d is not rig.of(axis):
                            await d.send(proto.b_map_speed(AXIS_CODE[axis], args.pct),
                                         note=f"map {axis} speed to {d.name}")
                            await asyncio.sleep(0.1)
            for d in rig.dev.values():
                await d.ask(proto.b_play_time(rig.o(d.kind)), "3001", "07", note="play time")


async def _link(rig: Rig) -> None:
    s, p = rig.dev[proto.SLIDER], rig.dev[proto.PONS]
    for d in (s, p):
        await d.ask(proto.B_STATUS, "08", note="status")
    await p.ask(proto.B_PAN_DIRECTION, "400402", note="pan direction")
    await p.ask(proto.B_ANNOUNCE_AXIS_TO_HEAD, "800", note="tell the PONS: your slider is an AXIS")
    await s.ask(proto.B_ANNOUNCE_PONS_TO_SLIDER, "800", note="tell the slider: your head is a PONS")


async def cmd_link(args) -> None:
    async with Rig(args, [proto.SLIDER, proto.PONS]) as rig:
        await _link(rig)
        rig.note("link handshake sent; see above which steps were answered")


async def cmd_run(args) -> None:
    confirm(args, "All axes will MOVE to point 1 and then run to the last point.")
    async with Rig(args, kinds_for(args)) as rig:
        devs = list(rig.dev.values())
        if len(devs) == 2 and not args.no_link:
            await _link(rig)
        for d in devs:
            await d.ask(proto.b_play_time(rig.o(d.kind)), "3001", "07", note="play time")
        try:
            waits = [d.box.expect("3501", "3503") for d in devs]
            for d in devs:
                await d.send(proto.b_back_to_start(rig.o(d.kind)), note="back to start")
            done, pending = await asyncio.wait(waits, timeout=args.timeout)
            if pending:
                sys.exit("Not every device reported 'back at start'. Run not started.")
            rig.note("all devices at start")
            await asyncio.sleep(args.settle)
            ends = [d.box.expect("140") for d in devs]
            sent = []
            for d in devs:
                await d.send(proto.b_run(rig.o(d.kind), args.video, "start"), note="start run")
                sent.append(time.monotonic())
            if len(sent) == 2:
                rig.note(f"start commands were {1000 * (sent[1] - sent[0]):.1f} ms apart")
            t0 = time.monotonic()
            done, pending = await asyncio.wait(ends, timeout=args.timeout)
            rig.note(f"run ended after {time.monotonic() - t0:.2f} s"
                     + ("" if not pending else " (TIMEOUT: not every device reported the end)"))
        finally:
            for d in devs:
                try:
                    await d.send(proto.b_run(rig.o(d.kind), args.video, "stop"), note="stop run")
                except Exception as e:  # noqa: BLE001
                    print(f"!! stop to {d.name} failed: {e}")
            await asyncio.sleep(0.3)


async def cmd_raw(args) -> None:
    kind = proto.SLIDER if args.dev == "slider" else proto.PONS
    body = bytes.fromhex(args.hex.replace(" ", ""))
    confirm(args, f"Send body {body.hex(' ')} to the {kind}? Only do this if you know what it does.")
    async with Rig(args, [kind]) as rig:
        d = rig.dev[kind]
        if args.expect:
            await d.ask(body, args.expect, addr=args.addr, note="raw")
        else:
            await d.send(body, args.addr, note="raw")
            await asyncio.sleep(args.wait)


async def cmd_stream(args) -> None:
    """Can the app steer an axis with a stream of speed updates? (free curves)"""
    confirm(args, f"The {args.axis} axis will MOVE for {args.seconds} s: speed rises to {args.pct} % and falls "
                  f"back, updated {args.hz} times per second. Watch and listen for stutter.")
    async with Rig(args, [AXIS_DEVICE[args.axis]]) as rig:
        d = rig.of(args.axis)
        before = await d.stop(args.axis, args.dir)
        seen_before = len(d.box.seen)
        period = 1.0 / args.hz
        start = time.monotonic()
        sent, late, integral, last_speed, last_t = 0, 0.0, 0.0, 0, start
        while True:
            now = time.monotonic()
            t = now - start
            integral += last_speed * (now - last_t)      # speed value x seconds actually commanded
            last_t = now
            if t >= args.seconds:
                break
            pct = max(args.pct * math.sin(math.pi * t / args.seconds), 1.0)   # half sine: 0 -> peak -> 0
            last_speed = proto.jog_speed(d.kind, pct)
            await d.jog(args.axis, args.dir, pct)
            sent += 1
            due = start + sent * period
            late = max(late, time.monotonic() - due)
            await asyncio.sleep(max(due - time.monotonic(), 0))
        during = d.box.seen[seen_before:]
        after = await d.stop(args.axis, args.dir)
        rig.note(f"stream {args.axis}: {sent} updates in {args.seconds} s ({sent / args.seconds:.1f} per second, "
                 f"asked {args.hz}); worst lateness of a write {1000 * late:.0f} ms")
        kinds = sorted({body.hex()[:4] for _, _, body in during})
        rig.note(f"frames from the device DURING the move: {len(during)}"
                 + (f", starting with {kinds}" if kinds else " (so position is not reported while moving)"))
        _delta(before, after)
        if before and after and integral > 0:
            for order in ("big", "little"):
                diff = abs(int.from_bytes(after, order, signed=True) - int.from_bytes(before, order, signed=True))
                rig.note(f"{diff / integral:.3f} steps per second for a speed value of 1 ({order}-endian)")
        print("\nNow say what you saw: smooth, or stepping/stuttering? Repeat with --hz 5, 10, 20, 50.")


async def cmd_abspoint(args) -> None:
    """Does a stored point accept a position the device did not report itself?"""
    confirm(args, f"The {args.axis} axis will MOVE: a point is stored {args.delta} steps away from the current "
                  f"position ({args.order}-endian) and the axis is sent there. If the byte order is wrong the "
                  f"target is far away, so the move is stopped after {args.wait} s whatever happens. "
                  "Run 'jog' and 'calib' first so the byte order is known. Stored points are overwritten.")
    async with Rig(args, [AXIS_DEVICE[args.axis]]) as rig:
        d = rig.of(args.axis)
        addr = d.addr_of(args.axis)
        here = await d.stop(args.axis)
        if here is None:
            sys.exit("No position reply; nothing stored.")
        start = int.from_bytes(here, args.order, signed=True)
        target = (start + args.delta).to_bytes(4, args.order, signed=True)
        await d.ask(proto.b_clean_points(), "03", "02", note="clean points")
        await asyncio.sleep(0.3)
        ok1 = await d.ask(proto.b_create_point(0, here, args.pct), "10", addr=addr, note="point 1 = where it is now")
        ok2 = await d.ask(proto.b_create_point(1, target, args.pct), "10", addr=addr,
                          note=f"point 2 = computed position {target.hex()}")
        for label, r in (("point 1", ok1), ("point 2 (computed)", ok2)):
            print(f"{label}: {'accepted' if r and r[1].hex().startswith('1001') else 'NOT confirmed'}")
        r = await d.ask(proto.b_read_point(1), "0302", addr=addr, note="read point 2 back")
        if r and len(r[1]) >= 9:
            print(f"point 2 reads back as {r[1][5:9].hex()} (stored {target.hex()})")
        try:
            await d.send(proto.b_goto_point(2, 1), note="go to point 2")
            await asyncio.sleep(args.wait)
        finally:
            after = await d.stop(args.axis)
        if after:
            end = int.from_bytes(after, args.order, signed=True)
            rig.note(f"abspoint {args.axis}: started {start}, asked {start + args.delta}, ended {end} "
                     f"(off by {end - (start + args.delta)} steps; moved {end - start})")
            print("Off by a few steps = the firmware accepts computed positions. Did not move = it does not,"
                  " or 'go to point' means something else.")


# ---------------------------------------------------------------- arguments

def build() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--sim", action="store_true", help="use the simulator, no Bluetooth")
    common.add_argument("--yes", action="store_true", help="skip the safety questions")
    common.add_argument("--max-pct", type=int, default=30, help="highest jog speed allowed, percent (default 30)")
    common.add_argument("--allow-unknown", action="store_true", help="let commands outside the allow-list through")
    common.add_argument("--scan-seconds", type=float, default=8.0)
    common.add_argument("--slider-addr", help="address from 'scan', if the name is not recognised")
    common.add_argument("--pons-addr")
    dev = argparse.ArgumentParser(add_help=False)
    dev.add_argument("--dev", choices=["slider", "pons", "both"], default="both")

    p = argparse.ArgumentParser(prog="zprobe", description="Zeapon AXIS + PONS hardware probe")
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("scan", help="list Bluetooth devices nearby")
    s.add_argument("--seconds", type=float, default=10.0)
    s.add_argument("--all", action="store_true", help="show every device, not only Zeapon ones")
    s.set_defaults(fn=cmd_scan, sim=False)

    s = sub.add_parser("gatt", parents=[common, dev], help="list services and characteristics")
    s.set_defaults(fn=cmd_gatt)
    s = sub.add_parser("info", parents=[common, dev], help="read-only queries: firmware, status, battery")
    s.set_defaults(fn=cmd_info)
    s = sub.add_parser("listen", parents=[common, dev], help="print everything the devices send")
    s.add_argument("--seconds", type=float, default=30.0)
    s.set_defaults(fn=cmd_listen)
    s = sub.add_parser("pos", parents=[common, dev], help="read the position of every axis (sends a stop)")
    s.set_defaults(fn=cmd_pos)

    for name, fn, text in (("jog", cmd_jog, "move one axis briefly, then stop"),
                           ("calib", cmd_calib, "jog, then enter the measured travel")):
        s = sub.add_parser(name, parents=[common], help=text)
        s.add_argument("axis", choices=["slide", "pan", "tilt"])
        s.add_argument("--dir", type=int, choices=[1, 2], default=1)
        s.add_argument("--pct", type=float, default=5.0, help="speed in percent (default 5)")
        s.add_argument("--ms", type=int, default=500, help="duration (default 500)")
        s.add_argument("--repeat-ms", type=int, default=0, help="re-send the jog this often (0 = send once)")
        s.set_defaults(fn=fn)

    s = sub.add_parser("stream", parents=[common], help="steer an axis with a stream of speed updates")
    s.add_argument("axis", choices=["slide", "pan", "tilt"])
    s.add_argument("--dir", type=int, choices=[1, 2], default=1)
    s.add_argument("--pct", type=float, default=15.0, help="peak speed in percent (default 15)")
    s.add_argument("--seconds", type=float, default=4.0)
    s.add_argument("--hz", type=float, default=20.0, help="speed updates per second (default 20)")
    s.set_defaults(fn=cmd_stream)

    s = sub.add_parser("abspoint", parents=[common], help="store a computed position as a point and go there")
    s.add_argument("axis", choices=["slide", "pan", "tilt"])
    s.add_argument("--delta", type=int, default=500, help="distance in steps, signed (default 500)")
    s.add_argument("--order", choices=["big", "little"], required=True, help="byte order found with 'jog'")
    s.add_argument("--pct", type=int, default=10, help="point speed in percent (default 10)")
    s.add_argument("--wait", type=float, default=5.0, help="seconds before the safety stop (default 5)")
    s.set_defaults(fn=cmd_abspoint)

    s = sub.add_parser("point", parents=[common, dev], help="keyframes: read, set, speed, goto, clean")
    s.add_argument("action", choices=["read", "set", "speed", "goto", "clean"])
    s.add_argument("index", type=int, nargs="?", default=1, help="point number, 1 = A, 2 = B ...")
    s.add_argument("--other", type=int, default=1, help="second argument of goto")
    s.add_argument("--pct", type=int, default=100, help="point speed in percent")
    s.add_argument("--wait", type=float, default=10.0, help="seconds to keep listening after goto")
    s.set_defaults(fn=cmd_point)

    s = sub.add_parser("link", parents=[common], help="handshake between slider and PONS")
    s.set_defaults(fn=cmd_link)

    s = sub.add_parser("run", parents=[common, dev], help="back to start, then run point 1 -> last point")
    s.add_argument("--video", action="store_true", help="video run instead of preview run")
    s.add_argument("--no-link", action="store_true", help="skip the link handshake")
    s.add_argument("--timeout", type=float, default=300.0)
    s.add_argument("--settle", type=float, default=1.0, help="pause at the start point, seconds")
    s.set_defaults(fn=cmd_run)

    s = sub.add_parser("raw", parents=[common], help="send one command body given as hex")
    s.add_argument("dev", choices=["slider", "pons"])
    s.add_argument("hex", help='body without address byte and terminator, e.g. "fe 04"')
    s.add_argument("--addr", type=int, choices=[0, 1, 2], default=0, help="slider address byte")
    s.add_argument("--expect", help="hex prefix of the reply to wait for")
    s.add_argument("--wait", type=float, default=3.0)
    s.set_defaults(fn=cmd_raw)
    return p


def main(argv: list[str] | None = None) -> None:
    args = build().parse_args(argv)
    try:
        asyncio.run(args.fn(args))
    except proto.Blocked as e:
        sys.exit(f"BLOCKED by the safety guard: {e}")
    except KeyboardInterrupt:
        sys.exit("\nInterrupted. Stop commands were sent to any axis this tool set moving.")


if __name__ == "__main__":
    main()
