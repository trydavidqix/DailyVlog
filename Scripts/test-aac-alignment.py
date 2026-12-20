"""Exercise Swift content alignment with decoded mono and stereo AAC. Synthetic only."""
import argparse
from fractions import Fraction
import json
from pathlib import Path
import runpy
import subprocess as sp
import tempfile

import numpy as np


reference = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))["reference"]


def test(rate, channels, meter):
    frames = 2 * rate
    original = np.stack([reference(frames, offset=i * 192000) for i in range(channels)], axis=1)
    with tempfile.TemporaryDirectory(prefix="appcam-align-") as tmp:
        audio = Path(tmp) / "control.m4a"
        sp.run(["ffmpeg", "-v", "error", "-xerror", "-nostdin", "-f", "f32le", "-ar", str(rate),
                "-ac", str(channels), "-i", "-", "-af", "volume=0.57", "-c:a", "aac",
                "-b:a", str(160000 * channels), "-movie_timescale", str(rate), audio],
               input=original.astype("<f4").tobytes(), check=True)
        stream = json.loads(sp.check_output(["ffprobe", "-v", "error", "-show_streams", "-of", "json",
                                             audio]))["streams"][0]
        if (stream["codec_name"] != "aac" or stream["channels"] != channels or stream["start_pts"] != 0
                or int(stream["sample_rate"]) != rate or stream["duration_ts"] * Fraction(stream["time_base"]) != 2):
            raise ValueError("Unexpected AAC track")
        raw = sp.check_output(["ffmpeg", "-v", "error", "-xerror", "-i", audio, "-f", "f32le", "-"])
    decoded = np.frombuffer(raw, dtype="<f4").reshape(-1, channels)
    if not frames <= len(decoded) < frames + 1024 or not np.isfinite(decoded).all():
        raise ValueError("Unexpected PCM range")
    padding = len(decoded) - frames
    decoded = decoded[:frames]
    cases = {"clean": (decoded, None)}
    for shift in (-1024, -1, 1, 1024):
        altered = np.zeros_like(decoded)
        if shift > 0:
            altered[shift:] = decoded[:-shift]
        else:
            altered[:shift] = decoded[-shift:]
        cases[f"shift_{shift}"] = (altered, shift)
    # Alter just one channel, keeping all counts and the other windows intact.
    for name, lo, hi in (("middle", frames // 3, frames * 2 // 3), ("end", frames * 2 // 3, frames)):
        altered = decoded.copy()
        altered[lo:hi, -1] = decoded[lo - 1:hi - 1, -1]
        cases[name] = (altered, 1)
    payload = original.astype("<f4").tobytes() + b"".join(v.tobytes() for v, _ in cases.values())
    measured = json.loads(sp.check_output([*meter, "--alignment", str(channels), str(frames)], input=payload))
    if measured != [expected for _, expected in cases.values()]:
        raise AssertionError((rate, channels, measured))
    return dict(rate=rate, channels=channels, frames=frames, padding=padding,
                detected_samples=dict(zip(cases, measured, strict=True)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meter", nargs=argparse.REMAINDER, required=True)
    command = parser.parse_args().meter
    print(json.dumps([test(rate, channels, command) for rate in (44100, 48000) for channels in (1, 2)], indent=2))
