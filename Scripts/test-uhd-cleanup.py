"""Interrupt real FFmpeg children in a short isolated test, keeping unrelated files."""
from pathlib import Path
import runpy
import subprocess as sp
import sys
import tempfile
import time
import unittest
from unittest.mock import patch


suite = runpy.run_path(str(Path(__file__).with_name("test-uhd-endurance.py")))


class CleanupTests(unittest.TestCase):
    def exercise(self, scenario):
        children = []
        popen = sp.Popen
        sleep = time.sleep

        def start(cmd):
            if children and scenario == "startup":
                raise OSError("second writer refused")
            if children and scenario == "failure":
                cmd = [sys.executable, "-c", "raise SystemExit(7)"]
            child = popen(cmd)
            children.append(child)
            return child

        interrupted = False

        def interrupt(delay):
            nonlocal interrupted
            sleep(delay)
            if not interrupted:
                interrupted = True
                raise KeyboardInterrupt

        with tempfile.TemporaryDirectory(prefix="appcam-cleanup-") as root:
            parent = Path(root)
            keep = parent / "existing.mov"
            keep.write_bytes(b"untouched")
            error = {"interrupt": KeyboardInterrupt, "failure": sp.CalledProcessError, "startup": OSError}[scenario]
            with self.assertRaises(error):
                with patch.object(sys, "argv", ["test", "--seconds", "10", "--temp", root]), \
                     patch.object(sp, "Popen", side_effect=start), \
                     patch.object(time, "sleep", side_effect=interrupt if scenario == "interrupt" else sleep):
                    suite["main"]()
            self.assertEqual(len(children), 1 if scenario == "startup" else 2)
            self.assertTrue(all(child.returncode is not None for child in children))
            self.assertEqual(list(parent.iterdir()), [keep])
            self.assertEqual(keep.read_bytes(), b"untouched")

    def test_interruption(self):
        self.exercise("interrupt")

    def test_second_encoder_failed(self):
        self.exercise("failure")

    def test_second_encoder_not_started(self):
        self.exercise("startup")


if __name__ == "__main__":
    unittest.main()
