"""Run with python3 -B -m unittest discover -s Tools -p test_session_switch_gate.py."""

import contextlib
import io
from pathlib import Path
import tempfile
import unittest

from SessionSwitchGate import check


def fixture():
    lines = ["Session switch bitmap 2840x1700"]
    for trial in range(1, 6):
        phases = ["first-long"] + ["repeat-short", "repeat-long"] * 4
        phases += ["repeat-short-from-inspector", "repeat-long-with-inspector"]
        if trial == 5:
            phases += ["leave-before-history-update", "return-after-history-update"]
        for phase in phases:
            lines.append(f"{phase}[{trial}] selected 0.80 ms, layout 120.00 ms, "
                         "strip 140.00 ms, data 170.00 ms, bitmap 175.00 ms")
    lines.append("switch-tabs complete")
    return lines


class SessionSwitchGateTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.logs = [Path(directory.name) / f"{i}.log" for i in range(3)]
        self.write(fixture())

    def write(self, lines):
        for path in self.logs:
            path.write_text("\n".join(lines))

    def result(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return check(self.logs)

    def test_independent_limits_and_exact_boundary(self):
        for phase, stage, limit in [
            ("repeat-short", "strip", 160), ("repeat-long", "strip", 160),
            ("repeat-short", "bitmap", 195), ("repeat-long", "bitmap", 200),
            ("repeat-long-with-inspector", "bitmap", 285), ("first-long", "bitmap", 475),
        ]:
            for fraction, status in [("00", 0), ("01", 2)]:
                with self.subTest(phase=phase, stage=stage, fraction=fraction):
                    old = "strip 140.00" if stage == "strip" else "bitmap 175.00"
                    self.write([line.replace(old, f"{stage} {limit}.{fraction}")
                                if line.startswith(phase + "[") else line for line in fixture()])
                    self.assertEqual(self.result(), status)

    def test_pooled_median_keeps_outliers(self):
        lines = [line.replace("bitmap 175.00", "bitmap 250.00")
                 if line.startswith("repeat-long[") else line for line in fixture()]
        self.logs[0].write_text("\n".join(lines))
        self.assertEqual(self.result(), 0)
        self.logs[1].write_text("\n".join(lines))
        self.assertEqual(self.result(), 2)

    def test_invalid_run_blocks_all_three(self):
        lines = fixture()
        for bad in [
            [], lines[1:], lines[:-1], lines[:-2] + lines[-1:],
            lines[:4] + lines[5:], lines[:4] + lines[3:],
            [lines[0].replace("2840x1700", "1420x850")] + lines[1:],
            [line.replace("140.00", "nan") for line in lines],
            [line.replace("175.00", "130.00") for line in lines],
        ]:
            self.logs[1].write_text("\n".join(bad))
            with self.assertRaises(ValueError):
                self.result()

    def test_missing_or_reused_log(self):
        with self.assertRaises(ValueError):
            check(self.logs[:2])
        with self.assertRaises(ValueError):
            check([self.logs[0]] * 3)
        self.logs[2].unlink()
        with self.assertRaises(FileNotFoundError):
            self.result()
