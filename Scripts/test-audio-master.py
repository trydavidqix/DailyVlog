"""Lossless audio experiment with marked synthetic MOVs, never personal media."""
from fractions import Fraction
import hashlib
import json
from pathlib import Path
import runpy
import tempfile

import numpy as np


sync = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))
RATE = sync["RATE"]
SECONDS = 300
COUNT = RATE * SECONDS
FPS = 30


def source():
    # 16-bit stereo with different content per channel, including both extremes.
    left = np.rint(sync["reference"](COUNT) * 131072).astype("<i2")
    right = np.random.default_rng(20261218).integers(-32768, 32768, COUNT, dtype="<i2")
    right[0:2] = [-32768, 32767]
    return np.column_stack((left, right))


def check(folder, stream, side, codec):
    sync_path, size = sync["encode"](folder, side, SECONDS, FPS, "clean", False, "avc")
    # Use two extra bits to store H and V at quarter amplitude without rounding.
    # This conversion represents the original integer exactly in 24-bit PCM.
    path = folder / f"{side}-{codec}.mov"
    raw = folder / "master.f32"
    command = ["ffmpeg", "-v", "error", "-y", "-nostdin", "-i", sync_path,
               "-f", "f32le", "-ar", RATE, "-ac", 2, "-i", raw,
               "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-c:a", codec]
    if codec == "alac":
        command += ["-sample_fmt", "s32p"]
    sync["run"](*command, path)
    info = json.loads(sync["run"]("ffprobe", "-v", "error", "-show_entries",
                                 "stream=codec_name,width,height,channels,sample_rate,bits_per_raw_sample,"
                                 "start_pts,time_base,duration_ts,nb_frames", "-of", "json", path))
    v, a = info["streams"]
    for track in (v, a):
        if track["start_pts"] != 0 or track["duration_ts"] * Fraction(track["time_base"]) != SECONDS:
            raise ValueError(f"{side}: timeline mismatch")
    if (int(v["nb_frames"]) != SECONDS * FPS or (v["width"], v["height"]) != size
            or a["codec_name"] != codec or a["channels"] != 2 or int(a["sample_rate"]) != RATE
            or int(a["bits_per_raw_sample"]) != 24):
        raise ValueError(f"Unexpected tracks {info}")

    # Compare every decoded sample and channel, including the first and last.
    pcm = folder / "decoded.f32"
    sync["run"]("ffmpeg", "-v", "error", "-y", "-nostdin", "-xerror", "-i", path, "-map", "0:a:0",
                "-f", "f32le", pcm)
    data = np.memmap(pcm, mode="r", dtype="<f4")
    if data.size != stream.size:
        raise ValueError("Unexpected sample count")
    digest = hashlib.sha256()
    for i in range(0, COUNT, RATE):
        expected = stream[i:i + RATE]
        block = data.reshape(-1, 2)[i:i + RATE]
        recovered = block * 131072
        if not np.array_equal(recovered, expected):
            raise ValueError(f"{side}: changed samples near second {i // RATE}")
        digest.update(recovered.astype("<i2").tobytes())
    # Keep a sample-level check separate from the intersample measurement.
    maximum = float(np.max(np.abs(data)))
    del data, block
    stats = sync["run"]("ffmpeg", "-v", "error", "-nostdin", "-i", path,
                        "-map", "0:a:0", "-af",
                        "aresample=192000:filter_size=64,astats=metadata=1:reset=0,"
                        "ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:file=-",
                        "-f", "null", "-").decode()
    db = float(stats.rstrip().split("=")[-1])
    print(json.dumps(dict(side=side, seconds=SECONDS, codec=codec, frames=int(v["nb_frames"]),
                          pcm_per_channel=COUNT, channels=2, peak=maximum, peak4_db=db,
                          recovered_sha256=digest.hexdigest(), total_bytes=path.stat().st_size)), flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="appcam-master-") as tmp:
        folder = Path(tmp)
        original = source()
        print(json.dumps(dict(original_sha256=hashlib.sha256(original.tobytes()).hexdigest())), flush=True)
        (original.astype("<f4") / 131072).tofile(folder / "master.f32")
        for codec in ["pcm_s24le", "alac"]:
            for side in sync["SIDES"]:
                check(folder, original, side, codec)
