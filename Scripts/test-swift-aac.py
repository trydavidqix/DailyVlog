"""Replay both long signals through production Swift gain and peak code, using FFmpeg for AAC."""
import argparse
import json
from pathlib import Path
import runpy
import re
import subprocess as sp
import tempfile

import numpy as np


sync = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))
RATE = sync["RATE"]


def test(seconds, command):
    with tempfile.TemporaryDirectory(prefix="appcam-swift-aac-") as tmp:
        source = Path(tmp) / "original.f32"
        audio = Path(tmp) / "delivery.m4a"
        with source.open("xb") as file:
            for start in range(0, seconds, 10):
                values = sync["reference"](10 * RATE, offset=start * RATE)
                values.reshape(5, -1)[:] *= np.array([4, .9, 2.4, 3.7, 1], dtype="<f4")[:, None]
                values.astype("<f4").tofile(file)

        def measure(stream, previous):
            args = [*command, *(str(entry["peak"]) for entry in previous)]
            value = json.loads(sp.check_output(args, stdin=stream))
            if value["frames"] != RATE * seconds:
                raise ValueError(f"Incorrect PCM length {value}")
            return value

        ffmpeg = ["ffmpeg", "-v", "error", "-xerror", "-nostdin", "-y"]
        with source.open("rb") as file:
            scans = [measure(file, [])]
        for _ in range(4):
            sp.run([*ffmpeg, "-f", "f32le", "-ar", str(RATE), "-ac", "1", "-i", source,
                    "-af", f'volume={scans[-1]["gainDB"]}dB:precision=float',
                    "-c:a", "aac", "-b:a", "160k", audio], check=True)
            with sp.Popen([*ffmpeg, "-i", audio, "-f", "f32le", "-"], stdout=sp.PIPE) as decode:
                check = measure(decode.stdout, scans)
                if decode.wait() != 0:
                    raise ValueError("Incomplete decode")
            scans.append(check)
            if check["accepted"]:
                if not -90 < check["peakDB"] <= -1:
                    raise AssertionError(check)
                # Cross-check the accepted file using a different interpolator.
                graph = ("aformat=sample_fmts=flt,aresample=192000:filter_size=64:osf=flt,"
                         "astats=measure_perchannel=none:measure_overall=Peak_level")
                probe = sp.run(["ffmpeg", "-nostats", "-nostdin", "-xerror", "-i", audio, "-af", graph,
                                "-c:a", "pcm_f32le", "-f", "null", "-"], stderr=sp.PIPE, check=True)
                level = float(re.findall(rb"Peak level dB: ([-0-9.]+)", probe.stderr)[-1])
                return dict(seconds=seconds, scans=scans, ffmpeg_peak4_db=level)
        raise ValueError("No verified candidate")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", nargs="+", type=int, choices=[10, 1800, 3600], default=[1800, 3600])
    parser.add_argument("--meter", nargs=argparse.REMAINDER, required=True, help="Swift executable and prefix arguments")
    options = parser.parse_args()
    for seconds in options.seconds:
        print(json.dumps(test(seconds, options.meter)), flush=True)
