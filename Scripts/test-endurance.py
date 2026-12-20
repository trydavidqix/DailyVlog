"""Synthetic 30/60 min MOV pairs. Run with Python 3.11+, NumPy and FFmpeg.

Logs go to stderr, while stdout contains one JSON report after both pairs pass.
Use temporary storage with at least 4 GB free. No external media is read.
"""
from pathlib import Path
from fractions import Fraction
import tempfile
import runpy
import hashlib
import json
import re
import subprocess
import sys
import time

import numpy as np


sync = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))
RATE, run = sync["RATE"], sync["run"]
CASES = [(1800, "lt", 30), (3600, "avc", 60)]
RAW = ["-f", "f32le", "-ar", RATE, "-ac", 1]


def log(*args):
    print(time.strftime("%H:%M:%S"), *args, file=sys.stderr, flush=True)


def prepare(folder, seconds, codec, fps):
    source = folder / "original.f32"
    envelope = np.array([4.0, 0.9, 2.4, 3.7, 1.0], dtype=np.float32)
    with source.open("xb") as file:
        for i in range(0, seconds, 10):
            block = sync["reference"](10 * RATE, offset=i * RATE)
            block.reshape(5, -1)[:] *= envelope[:, None]
            block.astype("<f4").tofile(file)
    channels = {}
    for side, rate in [("H", fps), ("V", 30)]:
        log(seconds, side, "PCM MOV")
        path, size = sync["encode"](folder, side, seconds, rate, "clean", False, codec, master=source)
        channels[side] = (path, rate, size)
    return channels


def verified(folder):
    source = folder / "original.f32"
    path = folder / "checked.m4a"

    def peak(audio):
        # Force floating point on both meters so overshoots cannot be clipped by conversion.
        meter = "astats=measure_perchannel=none:measure_overall=Peak_level"
        graph = f"aformat=sample_fmts=flt,{meter},aresample=192000:filter_size=64:osf=flt,{meter}"
        cmd = ["ffmpeg", "-nostats", "-nostdin", "-xerror", *audio, "-af", graph,
               "-c:a", "pcm_f32le", "-f", "null", "-"]
        log_data = subprocess.run(list(map(str, cmd)), check=True, stderr=subprocess.PIPE).stderr
        peaks = [float(p) for p in re.findall(rb"Peak level dB: ([-0-9.]+)", log_data)]
        if len(peaks) != 2 or not np.isfinite(peaks).all():
            raise ValueError("Missing or invalid meter")
        return max(peaks)

    unprocessed = [*RAW, "-i", source]
    original_peak = peak(unprocessed)
    gain = min(0, -1.2 - original_peak)
    attempts = []
    for _ in range(4):
        log("AAC encode", folder.name, gain)
        run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-y", *unprocessed,
            "-af", f"volume={gain}dB:precision=float", "-c:a", "aac", "-b:a", "160k", path)
        measured = peak(["-i", path])
        attempts.append({"gain_db": round(gain, 6), "decoded_peak4_db": measured})
        log("AAC measured", measured)
        if measured <= -1:
            return dict(original_peak4_db=original_peak, attempts=attempts)
        gain += -1.4 - measured
    raise ValueError("Peak still too high after four encodes from the original PCM")


def digest(path, stream):
    return run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", path, "-map", f"0:{stream}:0",
               "-c", "copy", "-f", "hash", "-hash", "sha256", "-").decode().strip().split("=")[1]


def check_master(path, seconds, fps):
    streams = json.loads(run("ffprobe", "-v", "error", "-show_entries",
                             "stream=codec_name,start_pts,duration_ts,time_base,nb_frames",
                             "-of", "json", path))["streams"]
    video, audio = streams
    if (audio["codec_name"] != "pcm_f32le" or int(audio["nb_frames"]) != seconds * RATE
            or int(video["nb_frames"]) != seconds * fps):
        raise ValueError(f"{path.name}: original track format or count changed")
    for track in streams:
        if track["start_pts"] != 0 or track["duration_ts"] * Fraction(track["time_base"]) != seconds:
            raise ValueError(f"{path.name}: original track range changed")


def verify_pair(folder, seconds, codec, channels, audio):
    with (folder / "original.f32").open("rb") as f:
        pcm_hash = hashlib.file_digest(f, "sha256").hexdigest()
    aac = folder / "checked.m4a"
    aac_hash = digest(aac, "a")
    result = dict(seconds=seconds, pcm_sha256=pcm_hash, aac_sha256=aac_hash, **audio)
    for side, (original, fps, size) in channels.items():
        log(seconds, side, "remux and verify")
        check_master(original, seconds, fps)
        if digest(original, "a") != pcm_hash:
            raise ValueError(f"{side}: lossless master mismatch")
        path = folder / ("copy-" + side + ".mov")
        run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-y", "-i", original, "-i", aac,
            "-map", "0:v:0", "-map", "1:a:0", "-c", "copy", path)
        video_hash = digest(original, "v")
        if digest(path, "v") != video_hash or digest(path, "a") != aac_hash:
            raise ValueError(f"{side}: payload changed in mux")
        measured = sync["measure"](path, seconds, fps, size, codec)
        sync["check"](side, measured, "clean", seconds)
        result[side] = dict(**measured, video_sha256=video_hash, original_bytes=original.stat().st_size,
                            export_bytes=path.stat().st_size)
        log(seconds, side, "ok", measured)
    return result


def main():
    report = dict(offline=True, ffmpeg=run("ffmpeg", "-version").decode().splitlines()[0],
                  rate=RATE, channels=1, master="pcm_f32le", export="aac", target_bps=160000,
                  peak_ceiling_db=-1.0, marker_bits=18, checks=[])
    for seconds, codec, fps in CASES:
        with tempfile.TemporaryDirectory(prefix="appcam-endurance-") as temp:
            folder = Path(temp)
            channels = prepare(folder, seconds, codec, fps)
            audio = verified(folder)
            report["checks"].append(verify_pair(folder, seconds, codec, channels, audio))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
