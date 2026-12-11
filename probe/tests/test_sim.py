"""Whole sequences against the simulator: python -m unittest discover -s tests"""
import asyncio
import contextlib
import io
import unittest

from zprobe import cli, proto, sim


class Sequences(unittest.TestCase):
    def setUp(self):
        self.links = {}
        self._orig = sim.SimLink

        def persistent(kind):                   # one simulated device per kind for the whole test
            if kind not in self.links:
                self.links[kind] = self._orig(kind)
            return self.links[kind]

        sim.SimLink = persistent

    def tearDown(self):
        sim.SimLink = self._orig

    def run_cmd(self, line):
        args = cli.build().parse_args(line.split() + ["--sim"])
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            asyncio.run(args.fn(args))
        return out.getvalue()

    def test_three_axis_a_to_b_run(self):
        self.run_cmd("point set 1")
        for axis in ("slide", "pan", "tilt"):
            self.run_cmd(f"jog {axis} --pct 20 --ms 150")
        self.run_cmd("point set 2")
        out = self.run_cmd("run --video --settle 0")
        self.assertIn("all devices at start", out)
        self.assertRegex(out, r"run ended after \d+\.\d+ s\n")
        self.assertNotIn("TIMEOUT", out)
        s, p = self.links[proto.SLIDER], self.links[proto.PONS]
        self.assertEqual(s.ignored + p.ignored, [], "the simulator did not understand a frame")
        # linked mode: each device is addressed with the other's axis codes
        self.assertIn(bytes.fromhex("0035020104") + proto.TERMINATOR, s.written)
        self.assertIn(bytes.fromhex("3502010103").ljust(12, b"\0"), p.written)
        # and every run ends with a stop to both
        self.assertEqual(s.written[-1], bytes.fromhex("0035020004") + proto.TERMINATOR)
        self.assertEqual(p.written[-1], bytes.fromhex("3502000103").ljust(12, b"\0"))
        self.assertEqual(len(s.axes[1].points), 2)
        self.assertEqual(len(p.axes[None].points), 2)

    def test_lone_slider_uses_suffix_03(self):
        self.run_cmd("point set 1 --dev slider")
        self.run_cmd("point set 2 --dev slider")
        self.run_cmd("run --dev slider --settle 0")
        self.assertIn(bytes.fromhex("0035010103") + proto.TERMINATOR, self.links[proto.SLIDER].written)

    def test_stream_sends_speed_updates_and_ends_stopped(self):
        out = self.run_cmd("stream slide --seconds 0.6 --hz 20 --pct 20")
        s = self.links[proto.SLIDER]
        jogs = [w for w in s.written if w[:3] == bytes.fromhex("010201") and w[4:6] != b"\0\0"]
        self.assertGreaterEqual(len(jogs), 8)
        self.assertGreater(len({w[4:6] for w in jogs}), 3, "the speed should change along the profile")
        self.assertEqual(s.axes[1].vel, 0)
        self.assertIn("frames from the device DURING the move: 0", out)
        self.assertRegex(out, r"(9\.[5-9]|10\.[0-5])\d* steps per second for a speed value of 1 \(big-endian\)")

    def test_computed_point_is_reached(self):
        out = self.run_cmd("abspoint tilt --delta -700 --order big --wait 0.6")
        self.assertIn("point 2 (computed): accepted", out)
        self.assertRegex(out, r"asked 44300, ended 44300 \(off by 0 steps; moved -700\)")
        self.assertEqual(self.links[proto.PONS].ignored, [])

    def test_interrupted_jog_still_stops(self):
        args = cli.build().parse_args("jog slide --ms 5000 --sim".split())

        async def go():
            task = asyncio.ensure_future(args.fn(args))
            await asyncio.sleep(0.3)
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        with contextlib.redirect_stdout(io.StringIO()):
            asyncio.run(go())
        s = self.links[proto.SLIDER]
        self.assertEqual(s.written[-1], bytes.fromhex("010201000000") + proto.TERMINATOR)
        self.assertEqual(s.axes[1].vel, 0)


if __name__ == "__main__":
    unittest.main()
