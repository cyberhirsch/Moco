"""Run with:  python -m unittest discover -s tests   (no Bluetooth needed)"""
import unittest

from zprobe import proto as p

H = bytes.fromhex


class Frames(unittest.TestCase):
    # Expected bytes are the worked examples in docs/PROTOCOL.md section 6 and 8.
    def test_slider_examples(self):
        self.assertEqual(p.frame(p.SLIDER, 0, p.B_FW), H("00fe040d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 1, p.b_jog(1, p.jog_speed(p.SLIDER, 50))), H("01020100021c0d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 2, p.b_jog(2, p.jog_speed(p.SLIDER, 100))), H("0202020004380d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 1, p.b_stop(1)), H("0102010000000d0a82"))
        step = H("a1b2c3d4")
        self.assertEqual(p.frame(p.SLIDER, 1, p.b_create_point(0, step)), H("01100032a1b2c3d4640d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 2, p.b_create_point(1, step)), H("02111032a1b2c3d4640d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 1, p.b_point_speed(50)), H("01010102580d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_play_time(H("03"))), H("003007030d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_back_to_start(H("03"))), H("00350400030d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_run(H("03"), True, "start")), H("00350201030d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_run(H("03"), False, "loop")), H("00350105030d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_clean_points()), H("000000000d0a82"))
        self.assertEqual(p.frame(p.SLIDER, 0, p.b_goto_point(1, 2)), H("000001020d0a82"))

    def test_slowest_slider_jog_is_12(self):
        self.assertEqual(p.jog_speed(p.SLIDER, 1), 12)
        self.assertEqual(p.jog_speed(p.PONS, 100), 1200)

    def test_pons_frames_are_12_bytes_without_addr(self):
        self.assertEqual(p.frame(p.PONS, None, p.B_STATUS), H("0800") + bytes(10))
        self.assertEqual(p.frame(p.PONS, None, p.b_jog(1, 60)), H("020100003c") + bytes(7))
        self.assertEqual(p.frame(p.PONS, None, p.b_back_to_start(H("0103"))), H("3504000103") + bytes(7))
        self.assertEqual(len(p.frame(p.PONS, None, p.b_map_point(1, 0, H("01020304")))), 12)

    def test_mapping_example(self):
        # section 8.3: S: 00 30 01 40 00 04 b0 T1..T4
        self.assertEqual(p.b_map_point(4, 0, H("0a0b0c0d")), H("3001400004b00a0b0c0d"))
        self.assertEqual(p.b_map_point(3, 1, H("0a0b0c0d")), H("3001311004b00a0b0c0d"))


class Parsing(unittest.TestCase):
    def test_slider_split_and_joined_notifications(self):
        sp = p.SliderParser()
        self.assertEqual(sp.feed(H("0103000100")), [])
        self.assertEqual(sp.feed(H("000d0a8200fd02550d0a82")),
                         [(1, H("0300010000")), (0, H("fd0255"))])

    def test_pons_blocks_are_trimmed(self):
        pp = p.PonsParser()
        self.assertEqual(pp.feed(H("0800") + bytes(10) + H("0200010203") + bytes(7)),
                         [(None, H("0800")), (None, H("0200010203"))])


class Guard(unittest.TestCase):
    def ok(self, kind, wire, **kw):
        p.check(kind, wire, max_speed=p.jog_speed(kind, 30), **kw)

    def test_firmware_update_is_never_sent(self):
        for body in ("fe01", "fe05", "fe0d0a", "4f5441", "4f5442"):
            for unknown in (False, True):
                with self.assertRaises(p.Blocked):
                    self.ok(p.SLIDER, p.frame(p.SLIDER, 0, H(body)), allow_unknown=unknown)
                with self.assertRaises(p.Blocked):
                    self.ok(p.PONS, p.frame(p.PONS, None, H(body)), allow_unknown=unknown)
        with self.assertRaises(p.Blocked):       # raw data block, no terminator
            self.ok(p.SLIDER, H("0d0a800001aabbcc"), allow_unknown=True)
        with self.assertRaises(p.Blocked):
            self.ok(p.SLIDER, H("4f54410d0a82"), allow_unknown=True)

    def test_speed_limit_and_unknowns(self):
        self.ok(p.SLIDER, p.frame(p.SLIDER, 1, p.b_jog(1, p.jog_speed(p.SLIDER, 30))))
        with self.assertRaises(p.Blocked):
            self.ok(p.SLIDER, p.frame(p.SLIDER, 1, p.b_jog(1, p.jog_speed(p.SLIDER, 31) + 12)))
        with self.assertRaises(p.Blocked):
            self.ok(p.SLIDER, p.frame(p.SLIDER, 0, H("ff")))
        with self.assertRaises(p.Blocked):
            self.ok(p.SLIDER, p.frame(p.SLIDER, 0, H("fe06")))
        self.ok(p.SLIDER, p.frame(p.SLIDER, 0, H("fe06")), allow_unknown=True)

    def test_every_probe_command_passes(self):
        step = H("00010203")
        bodies = [p.B_FW, p.B_STATUS, p.B_SPEED_LEVEL, p.B_BATT_SLIDER, p.B_BATT_PONS,
                  p.B_PAN_DIRECTION, p.B_ANNOUNCE_AXIS_TO_HEAD, p.B_ANNOUNCE_PONS_TO_SLIDER,
                  p.b_stop(), p.b_create_point(5, step), p.b_read_point(5), p.b_point_speed(100),
                  p.b_map_point(4, 5, step), p.b_map_speed(1, 50), p.b_play_time(H("04")),
                  p.b_back_to_start(H("04")), p.b_run(H("04"), True, "stop"),
                  p.b_run(H("04"), False, "loop"), p.b_clean_points(), p.b_goto_point(2, 1)]
        for b in bodies:
            self.ok(p.SLIDER, p.frame(p.SLIDER, 0, b))
            self.ok(p.PONS, p.frame(p.PONS, None, b))


if __name__ == "__main__":
    unittest.main()
