"""Zeapon AXIS slider and PONS head: frame building, parsing and the safety guard.

Pure functions, no Bluetooth. Layouts come from ../docs/PROTOCOL.md,
which was read from the vendor app's code and is NOT yet confirmed on hardware.
"""
from __future__ import annotations

SLIDER_SERVICE = "00000001-1212-efde-1523-785fef13d123"
SLIDER_WRITE = "0000f001-1212-efde-1523-785fef13d123"
SLIDER_NOTIFY = "0000f004-1212-efde-1523-785fef13d123"
PONS_SERVICE = "0000f001-1212-efde-1523-785fef13d123"
PONS_CHAR = "0000ff02-1212-efde-1523-785fef13d123"  # write and notify

TERMINATOR = bytes.fromhex("0d0a82")
PONS_FRAME_LEN = 12
MAX_SPEED = 1200

SLIDER, PONS = "slider", "pons"


def kind_from_name(name: str | None) -> str | None:
    """Device kind from the advertised name, as the vendor app decides it."""
    if not name:
        return None
    if name.startswith("ZP-AXIS Slider"):
        return SLIDER
    if "PONS Pan" in name:
        return PONS
    return None


# ---------------------------------------------------------------- framing

def frame(kind: str, addr: int | None, body: bytes) -> bytes:
    """Wrap a command body for the wire.

    slider: [addr][body] 0d 0a 82     (addr 0 = device, 1 = slide, 2 = pan)
    pons:   [body] zero-padded to 12 bytes, no addr, no terminator
    """
    if kind == SLIDER:
        if addr not in (0, 1, 2):
            raise ValueError("slider addr must be 0, 1 or 2")
        return bytes([addr]) + body + TERMINATOR
    if kind == PONS:
        if len(body) > PONS_FRAME_LEN:
            raise ValueError("PONS body longer than 12 bytes")
        return body.ljust(PONS_FRAME_LEN, b"\x00")
    raise ValueError(kind)


class SliderParser:
    """Reassembles notifications into frames split on 0d 0a 82.

    Returns (addr, body) tuples. The vendor app drops a buffer that holds no
    terminator; this keeps the remainder so a split frame is not lost.
    """

    def __init__(self) -> None:
        self.buf = b""

    def feed(self, data: bytes) -> list[tuple[int, bytes]]:
        self.buf += data
        out = []
        while True:
            i = self.buf.find(TERMINATOR)
            if i < 0:
                break
            piece, self.buf = self.buf[:i], self.buf[i + 3:]
            if len(piece) >= 2:
                out.append((piece[0], piece[1:]))
        if len(self.buf) > 64:  # garbage guard
            self.buf = b""
        return out


# Reply lengths the vendor app keeps per opcode prefix (PONS only), in bytes.
_PONS_TRIM = [
    ("03", 9), ("400402", 4), ("400410", 12), ("400411", 9), ("400412", 5),
    ("fe010a", 12), ("3001", 10), ("fe02", 12), ("2009", 4), ("2007", 4),
    ("3008", 4), ("3009", 5), ("2109", 4), ("1001", 3), ("1002", 3),
    ("08", 2), ("02", 5), ("0101", 3), ("1f10", 10),
]


class PonsParser:
    """Cuts notifications into 12-byte blocks and trims them like the app does."""

    def __init__(self) -> None:
        self.buf = b""

    def feed(self, data: bytes) -> list[tuple[None, bytes]]:
        self.buf += data
        out = []
        while len(self.buf) >= PONS_FRAME_LEN:
            block, self.buf = self.buf[:PONS_FRAME_LEN], self.buf[PONS_FRAME_LEN:]
            h = block.hex()
            for prefix, n in _PONS_TRIM:
                if h.startswith(prefix):
                    block = block[:n]
                    break
            out.append((None, block))
        return out

    def flush(self) -> bytes:
        """Bytes that did not fill a 12-byte block (worth logging)."""
        rest, self.buf = self.buf, b""
        return rest


# ---------------------------------------------------------------- bodies

def be16(v: int) -> bytes:
    return int(v).to_bytes(2, "big")


def jog_speed(kind: str, pct: float) -> int:
    """Speed value for a jog at pct percent (1..100)."""
    pct = abs(pct)
    if kind == SLIDER:
        p = int(pct * 0.9) or 1          # the app scales the slider by 0.9
    else:
        p = int(pct)
    return MAX_SPEED * p // 100


def b_jog(direction: int, speed: int) -> bytes:
    if direction not in (1, 2):
        raise ValueError("direction must be 1 or 2")
    return bytes([0x02, direction, 0x00]) + be16(speed)


def b_stop(direction: int = 1) -> bytes:
    return b_jog(direction, 0)


def point_speed(pct: int) -> int:
    return MAX_SPEED * int(pct) // 100


def b_create_point(index: int, step: bytes, pct: int = 100) -> bytes:
    """1i i0 VV S1..S4 PP ; index 0 = A, 1 = B ..."""
    if not 0 <= index <= 5 or len(step) != 4:
        raise ValueError("index 0..5 and a 4-byte step")
    return (bytes([0x10 | index, index << 4, point_speed(pct) // 24])
            + step + bytes([pct]))


def b_read_point(index: int) -> bytes:
    return bytes([0x03, index + 1])


def b_point_speed(pct: int) -> bytes:
    return bytes([0x01, 0x01]) + be16(point_speed(pct))


def b_map_point(axis_code: int, index: int, step: bytes, pct: int = 100) -> bytes:
    """Linked mode: tell a device about a peer axis' keyframe. 30 01 [c i][i 0] VH VL step"""
    return (bytes([0x30, 0x01, (axis_code << 4) | index, index << 4])
            + be16(point_speed(pct)) + step)


def b_map_speed(axis_code: int, pct: int) -> bytes:
    return bytes([0x30, 0x02, axis_code << 4]) + be16(point_speed(pct))


B_FW = bytes.fromhex("fe04")
B_STATUS = bytes.fromhex("0800")
B_SPEED_LEVEL = bytes.fromhex("fe07")
B_BATT_SLIDER = bytes.fromhex("fd02")
B_BATT_PONS = bytes.fromhex("fe02")
B_PAN_DIRECTION = bytes.fromhex("400402")
B_ANNOUNCE_AXIS_TO_HEAD = bytes.fromhex("8006")   # sent to the PONS
B_ANNOUNCE_PONS_TO_SLIDER = bytes.fromhex("8001")  # sent to the slider


def b_play_time(o: bytes) -> bytes:
    return bytes.fromhex("3007") + o


def b_back_to_start(o: bytes) -> bytes:
    return bytes.fromhex("350400") + o


def b_run(o: bytes, video: bool, action: str) -> bytes:
    """action: start | loop | stop"""
    code = {"stop": 0x00, "start": 0x01, "loop": 0x05}[action]
    return bytes([0x35, 0x02 if video else 0x01, code]) + o


# Point housekeeping differs by one leading 00 between the two devices
# (the slider's comes from the addr byte 00, so both use the same bodies here).
def b_clean_points() -> bytes:
    return bytes.fromhex("000000")


def b_goto_point(a: int, b: int) -> bytes:
    """00 AA BB, 1-based point numbers. Same bytes as 'delete point' for (i, 1)."""
    return bytes([0x00, a, b])


# ---------------------------------------------------------------- guard

class Blocked(Exception):
    pass


# Firmware-update traffic. Never sent, whatever flag is given.
_OTA_BODY = ("fe01", "fe05", "fe0d", "4f54", "0d0a")
# Known-harmless bodies, by hex prefix. Anything else needs allow_unknown.
_OK_BODY = (
    "fe04", "0800", "fe07", "fd02", "fe02", "400402", "3007",   # queries
    "02",                                                      # jog / stop (checked below)
    "10", "11", "12", "13", "14", "15",                        # create point 0..5
    "03",                                                      # read point
    "0101",                                                    # point speed
    "00",                                                      # clean / delete / go to point
    "3001", "3002",                                            # linked-mode mapping
    "8006", "8001",                                            # link announcements
    "350400", "350100", "350101", "350105",                    # back to start, preview
    "350200", "350201", "350205",                              # video run
)


def check(kind: str, wire: bytes, *, max_speed: int, allow_unknown: bool = False) -> None:
    """Raise Blocked unless this wire frame is safe to send."""
    whole = wire.hex()
    if kind == SLIDER:
        if not wire.endswith(TERMINATOR):
            raise Blocked("slider frame without terminator (raw frames are firmware-update traffic)")
        body = wire[1:-3]
        if wire[0] not in (0, 1, 2):
            raise Blocked(f"addr {wire[0]:02x} is not 00/01/02")
    else:
        if len(wire) != PONS_FRAME_LEN:
            raise Blocked("PONS frame is not 12 bytes")
        body = wire
    h = body.hex()
    if any(whole.startswith(p) or h.startswith(p) for p in _OTA_BODY):
        raise Blocked(f"firmware-update prefix in {whole}: never sent by this tool")
    if h.startswith("ff"):
        raise Blocked("'close device' (ff) is not sent: effect unknown")
    if h.startswith("02"):
        if len(body) < 5 or body[1] not in (1, 2):
            raise Blocked("jog direction must be 01 or 02")
        speed = int.from_bytes(body[3:5], "big")
        if speed > max_speed:
            raise Blocked(f"jog speed {speed} above the limit {max_speed} (raise with --max-pct)")
        return
    if not any(h.startswith(p) for p in _OK_BODY) and not allow_unknown:
        raise Blocked(f"body {h} is not on the allow-list (use --allow-unknown to send anyway)")


# ---------------------------------------------------------------- decoding

def describe_step(step: bytes) -> str:
    """A position is 4 opaque bytes. Show the plausible readings side by side."""
    return (f"{step.hex()}  be={int.from_bytes(step, 'big', signed=True)}"
            f"  le={int.from_bytes(step, 'little', signed=True)}")


def describe(kind: str, addr: int | None, body: bytes) -> str:
    """Best-effort label for a received frame (labels are from the app code)."""
    h = body.hex()
    table = [
        ("fe04", "firmware version"), ("fe07", "speed level / percent"),
        ("fd02", "battery (slider)"), ("fe02", "battery (head)"),
        ("08", "device status"), ("3001", "play time ms"), ("07", "play time (old)"),
        ("400402", "pan direction (01=H 02=V)"), ("1001", "create point: ok"),
        ("10", "create point reply"), ("0101", "point speed reply"),
        ("1f10", "position update / hardware set-point button"),
        ("140", "run reached its end"), ("3501", "back to start (3501)"),
        ("3503", "back to start (3503)"), ("8001", "announce echo"),
        ("8006", "announce echo"), ("800", "announce reply"),
        ("0500", "timelapse finished"), ("0502", "timelapse finished"),
    ]
    for p, label in table:
        if h.startswith(p):
            return label
    if kind == SLIDER and h.startswith("03") and len(body) == 5:
        return "slide position: " + describe_step(body[1:5])
    if h.startswith("03") and len(body) >= 9:
        return (f"point {body[1]}: flag={body[2]:02x} speed={int.from_bytes(body[3:5], 'big')}"
                f" step={describe_step(body[5:9])}")
    if h.startswith("02") and len(body) >= 5:
        return "position: " + describe_step(body[1:5])
    return "?"
