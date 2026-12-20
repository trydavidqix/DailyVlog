"""Offline MOV controls. Requires NumPy and FFmpeg with prores_ks, libx264 and AAC."""

import argparse
from fractions import Fraction
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np


RATE = 48_000
LIMIT = 48  # A 1 ms experimental limit per marker, independent of the AAC packet size.
SIDES = ("H", "V")


def run(*args):
    return subprocess.check_output([str(arg) for arg in args])


def reference(count, *, offset=0):
    # Same deterministic 12 kHz chips as SyncProbeTests, four PCM frames per chip.
    if offset % 4:
        raise ValueError("The reference must start on a chip boundary")
    x = np.arange(offset // 4, (offset + count + 3) // 4, dtype=np.uint32) * np.uint32(0x9E3779B9)
    x ^= x >> 16
    x *= np.uint32(0x85EBCA6B)
    return (((x >> 24).astype(np.float32) - 128) / 512).repeat(4)[:count]


def encode(folder, side, seconds, fps, fault, full, codec, *, master=None):
    frames, samples = seconds * fps, seconds * RATE
    if not 1 <= frames <= 262144:
        raise ValueError("An 18-bit marker cannot represent this many frames")
    ids = np.arange(frames, dtype=np.uint32)
    if fault == "wrap-repeat":
        ids[4096] = ids[0]
    if fault == "high-bits":
        # An old 16-bit decoder would mistake these for their original frames.
        ids[5] += 65536
        ids[6] += 131072
    if fault == "repeat":
        ids[4] = ids[2]
    if fault == "lost-start":
        ids = ids[2:]
    if fault == "lost-last":
        ids = ids[:-1]
    if fault == "repeat-initial":
        ids[1:3] = 0

    # Paired rows contain complementary bits so black frames cannot look like tick 0.
    bits = ((ids[:, None] | 0x80000) >> np.arange(20)) & 1
    bars = np.stack((bits, 1 - bits), axis=1).astype("uint8") * 255
    video = folder / "bars.gray"
    bars.tofile(video)
    if master is not None:
        if fault != "clean" or master.stat().st_size != samples * 4:
            raise ValueError("Endurance controls require a complete Float32 source")
        sound = master
    else:
        sound = folder / "sound.f32"
        generate_audio(sound, samples, fault, seconds)

    path = folder / (side + ".mov")
    if full:
        width, height = (3840, 2160) if full == side else (1920, 1080)
        if side == "V":
            width, height = height, width
    elif master is not None:
        width, height = (160, 90) if side == "H" else (90, 160)
    else:
        width, height = (320, 180) if side == "H" else (180, 320)
    filters = f"scale={width}:{height}:flags=neighbor,setsar=1"
    if fault == "gap":
        filters += r",select=not(eq(n\,30))"
    if codec == "lt":
        encoder = ["-c:v", "prores_ks", "-profile:v", "1", "-pix_fmt", "yuv422p10le"]
    else:
        encoder = ["-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p"]
    audio = ["-c:a", "pcm_f32le"] if master is not None else ["-c:a", "aac", "-b:a", "96k"]
    run("ffmpeg", "-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pixel_format", "gray",
        "-video_size", "20x2", "-framerate", fps, "-i", video,
        "-f", "f32le", "-ar", RATE, "-ac", 1, "-i", sound,
        "-vf", filters, "-fps_mode", "passthrough", *encoder, "-threads:v", 8,
        *audio, "-video_track_timescale", 60000, path)
    return path, (width, height)


def generate_audio(sound, samples, fault, seconds):
    pcm = reference(samples)
    if fault == "late":
        pcm = np.pad(pcm[:-156], (156, 0))
    if fault == "early":
        pcm = np.pad(pcm[156:], (0, 156))
    if fault == "drift":
        # A discontinuity after one second, with no change in total duration.
        pcm[RATE:] = pcm[RATE - 156:-156].copy()
    if fault == "truncated":
        # Reproduce a hypothesis, not a capture-device trace. Start at 100 s,
        # truncate fractional packet times, trim overlaps and pack the rest
        # without the gaps. Pad the tail so duration alone still looks correct.
        starts = [int((100 + tick / 30) * RATE) for tick in range(seconds * 30)]
        cuts = [i * 1600 for i in range(1, len(starts)) if starts[i] - starts[i - 1] == 1599]
        gaps = sum(b - a == 1601 for a, b in zip(starts, starts[1:]))
        if len(cuts) != gaps or gaps != {65: 150, 66: 156}[seconds]:
            raise ValueError("Unexpected timestamp truncation pattern")
        pcm = np.pad(np.delete(pcm, cuts), (0, len(cuts)))
    if fault == "silent":
        pcm[:] = 0
    if fault == "clip":
        pcm = np.clip(pcm * 12, -1, 1)
    pcm.astype("<f4").tofile(sound)


def measure(path, seconds, fps, size, codec):
    info = json.loads(run("ffprobe", "-v", "error", "-show_entries",
                          "stream=codec_type,codec_tag_string,width,height,sample_rate,channels,time_base,duration_ts:"
                          "frame=media_type,pts,nb_samples", "-of", "json", path))
    video, audio = info["streams"]
    if ((video["width"], video["height"]) != size or audio["channels"] != 1
            or int(audio["sample_rate"]) != RATE or audio["codec_tag_string"] != "mp4a"
            or video["codec_tag_string"] != ("apcs" if codec == "lt" else "avc1")):
        raise ValueError("Unexpected stream configuration")
    vtime = Fraction(video["time_base"])
    atime = Fraction(audio["time_base"])
    pictures = [f for f in info["frames"] if f["media_type"] == "video"]
    packets = [f for f in info["frames"] if f["media_type"] == "audio"]
    faults = set()
    raw = run("ffmpeg", "-v", "error", "-xerror", "-i", path, "-map", "0:v:0",
              "-vf", "scale=20:2:flags=area", "-fps_mode", "passthrough", "-f", "rawvideo",
              "-pix_fmt", "gray", "-")
    cells = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 2, 20)
    if len(cells) != len(pictures):
        raise ValueError("Decoder and probe disagree on frame count")
    if not np.all((cells[:, 0] > 128) != (cells[:, 1] > 128)):
        faults.add("unreadable")
    codes = (cells[:, 0] > 128) @ (1 << np.arange(20))
    if not np.all(codes >> 18 == 2):
        faults.add("unreadable")
    ids = codes & 262143
    expected = seconds * fps
    missing = sorted(set(range(expected)) - set(ids))
    repeats = len(ids) - len(set(ids))
    if missing or len(ids) != expected:
        faults.add("missing")
    if repeats:
        faults.add("repeat")
    pts = [p["pts"] * vtime * fps for p in pictures]
    if any(t != i for i, t in enumerate(pts)):
        faults.add("video-pts")
    if any(t != int(identity) for t, identity in zip(pts, ids)):
        faults.add("identity")

    # Keep PCM memory bounded even for hour-long MOVs. The correlation
    # window fits inside each 30/60 fps interval, including chunk boundaries.
    peak, samples, weak, lags = measure_sound(path, seconds, fps)
    if peak >= 1:
        faults.add("clip")
    start = packets[0]["pts"] * atime * RATE
    cursor = start
    for p in packets:
        if p["pts"] * atime * RATE != cursor:
            faults.add("audio-pts")
        cursor = p["pts"] * atime * RATE + p["nb_samples"]
    useful = seconds * RATE
    duration = audio["duration_ts"] * atime * RATE
    if start != 0 or duration != useful or not 0 <= samples - useful < 1024:
        faults.add("audio-range")
    if cursor - start != samples:
        faults.add("audio-pts")
    if weak:
        faults.add("weak")
    if any(abs(x) > LIMIT for x in lags):
        faults.add("sync")
    if lags and max(lags) - min(lags) > LIMIT:
        faults.add("drift")
    return dict(codec=video["codec_tag_string"], size=size, frames=len(ids),
                missing=list(map(int, missing[:12])), repeats=repeats, fps=fps,
                pcm=samples, tail=samples - useful, weak=weak,
                lag=[min(lags), max(lags)] if lags else [], peak=round(peak, 5),
                faults=sorted(faults))


def measure_sound(path, seconds, fps):
    peak, samples, weak, lags = 0.0, 0, 0, []
    args = ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", path,
            "-map", "0:a:0", "-f", "f32le", "-"]
    with subprocess.Popen(args, stdout=subprocess.PIPE) as decoder:
        for start in range(0, seconds, 10):
            duration = min(10, seconds - start)
            data = decoder.stdout.read(duration * RATE * 4)
            values = np.frombuffer(data, dtype="<f4")
            if not np.isfinite(values).all() or not len(values):
                raise ValueError("Invalid PCM")
            peak = max(peak, float(np.max(np.abs(values))))
            samples += len(values)
            truth = reference(duration * RATE, offset=start * RATE)
            weak += correlate(truth, values, duration * fps, fps, lags)
        tail = np.frombuffer(decoder.stdout.read(4096), dtype="<f4")
        if len(tail) >= 1024 or not np.isfinite(tail).all():
            raise ValueError("Invalid PCM tail")
        if len(tail):
            samples += len(tail)
            peak = max(peak, float(np.max(np.abs(tail))))
    if decoder.returncode:
        raise subprocess.CalledProcessError(decoder.returncode, args)
    return peak, samples, weak, lags


def correlate(truth, values, expected, fps, lags):
    # Cross-correlate a different signature in each frame. Keep the signed lag.
    weak = 0
    for i in range(expected):
        center = (2 * i + 1) * RATE // (2 * fps)
        lo = center - 128
        token = truth[lo:lo + 256]
        search = values[lo - 256:lo + 512]
        if len(search) != 768:
            weak += 1
            continue
        scores = np.correlate(search, token, mode="valid")
        best = int(scores.argmax())
        match = search[best:best + 256]
        norm = float(np.linalg.norm(token) * np.linalg.norm(match))
        if norm <= 0 or scores[best] < 0.65 * norm:
            weak += 1
            continue
        lags.append(best - 256)
    return weak


def check(side, result, fault, seconds):
    expected = {
        "clean": set(), "repeat": {"identity", "missing", "repeat"},
        "repeat-initial": {"identity", "missing", "repeat"},
        "wrap-repeat": {"identity", "missing", "repeat"},
        "high-bits": {"identity", "missing"},
        "lost-start": {"missing", "identity"}, "lost-last": {"missing"},
        "gap": {"missing", "video-pts"}, "early": {"sync"}, "late": {"sync"},
        "truncated": {"sync", "drift"}, "drift": {"sync", "drift"}, "silent": {"weak"}, "clip": {"clip"},
    }
    missing = {"wrap-repeat": [4096], "high-bits": [5, 6], "repeat": [4], "repeat-initial": [1, 2], "lost-start": [0, 1],
               "lost-last": [seconds * result["fps"] - 1], "gap": [30]}
    lag = {"early": [-156, -156], "late": [156, 156], "drift": [0, 156]}
    if fault == "truncated":
        lag[fault] = [-{65: 150, 66: 156}[seconds], 0]
    if (set(result["faults"]) != expected[fault] or result["missing"] != missing.get(fault, [])
            or result["lag"] != lag.get(fault, [] if fault == "silent" else [0, 0])):
        raise AssertionError(f"{side} {fault}: unexpected measurement {result}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--long", action="store_true", help="Also encode 65 and 66 s at reduced resolution.")
    parser.add_argument("--uhd", action="store_true", help="Also run 2 s ProRes LT pairs in both UHD/HD orientations.")
    parser.add_argument("--long-uhd", action="store_true", help="Also encode 65 s UHD H and 66 s UHD V, offline.")
    parser.add_argument("--endurance", action="store_true", help="Add 5 min LT and 10 min mixed FPS at reduced size.")
    parser.add_argument("--hd-pair", action="store_true", help="Add two minutes of HD ProRes LT per orientation.")
    parser.add_argument("--uhd-pair", action="store_true", help="Add two minutes of UHD horizontal and HD vertical LT.")
    args = parser.parse_args()
    cases = [(2, 30, "lt", False, None, "clean"), (2, 60, "avc", False, None, "clean")]
    for i, fault in enumerate(("repeat", "late", "early", "lost-start", "lost-last", "gap",
                               "repeat-initial", "drift", "silent", "clip")):
        cases.append((2, 30, "lt", False, SIDES[i % 2], fault))
    cases.append((2, 60, "mixed", False, None, "clean"))
    if args.long:
        cases.extend((n, 30, "lt", False, None, "clean") for n in (65, 66))
        cases.extend([(65, 30, "lt", False, "H", "truncated"), (66, 30, "lt", False, "V", "truncated")])
    if args.uhd:
        cases.extend((2, 30, "lt", side, None, "clean") for side in SIDES)
    if args.long_uhd:
        cases.extend([(65, 30, "lt", "H", None, "clean"), (66, 30, "lt", "V", None, "clean")])
    if args.endurance:
        cases.extend([(2, 60, "avc", False, "V", "high-bits"),
                      (300, 30, "lt", False, None, "clean"), (600, 60, "mixed", False, None, "clean"),
                      (70, 60, "avc", False, "V", "wrap-repeat")])
    if args.hd_pair:
        cases.append((120, 30, "lt", "HD", None, "clean"))
    if args.uhd_pair:
        cases.append((120, 30, "lt", "H", None, "clean"))
    with tempfile.TemporaryDirectory(prefix="appcam-sync-") as temp:
        for seconds, fps, codec, full, affected, fault in cases:
            pair = {}
            for side in SIDES:
                mutation = fault if affected == side else "clean"
                rate = 30 if codec == "mixed" and side == "V" else fps
                strategy = "avc" if codec == "mixed" else codec
                path, size = encode(Path(temp), side, seconds, rate, mutation, full, strategy)
                result = measure(path, seconds, rate, size, strategy)
                check(side, result, mutation, seconds)
                pair[side] = result
            print(json.dumps(dict(seconds=seconds, mutation=fault, side=affected, **pair)), flush=True)


if __name__ == "__main__":
    main()
