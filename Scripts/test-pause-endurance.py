"""Offline dual ProRes LT tests with pauses on a simulated 48 kHz sensor clock.

Requires FFmpeg, ffprobe, PyAV and NumPy. Uses only synthetic temporary media.
"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shutil
import subprocess as sp
import tempfile

import numpy as np


uhd = runpy.run_path(str(Path(__file__).with_name("test-uhd-endurance.py")))
base, sync, log = uhd["base"], uhd["sync"], uhd["log"]
RATE, FPS = uhd["RATE"], uhd["FPS"]
STEP = RATE // FPS
PACKET = 1024
EPOCH = 100 * RATE + 12


def schedule(frames):
    # Useful frame to resume, gap length in sensor ticks. Include back-to-back
    # cuts, odd boundaries near 1 s, non-round minutes and the very last ticks.
    cuts = [1, 29, 31] + list(range(60 * FPS + 7, frames - 30, 180 * FPS + 1))
    cuts += [frames // 2, frames - 3]
    gaps = [1, 15, 97, 30, 211, 900, 2, 450, 31, 5]
    return [(f, gaps[i % len(gaps)]) for i, f in enumerate(sorted(set(cuts)))]


def prepare(folder, seconds, cuts):
    """Simulate an input clock that keeps running while the output is paused."""
    folder.mkdir()
    frames = seconds * FPS
    wall = frames + sum(gap for _, gap in cuts)
    if wall >= 1 << 18:
        raise ValueError("Too many raw ticks")
    ids = np.arange(wall, dtype=np.uint32)
    raw = folder / "wall.f32"
    with raw.open("xb") as file:
        for i in range(0, wall, 300):
            count = min(300, wall - i) * STEP
            pcm = sync["reference"](count, offset=i * STEP)
            gains = np.array([4, .9, 2.4, 3.7, 1], dtype="<f4")
            pcm.reshape(-1, STEP)[:] *= gains[(np.arange(i, i + count // STEP) // 60) % 5, None]
            pcm.astype("<f4").tofile(file)

    cursor = offset = split_edges = 0
    with raw.open("rb") as source, (folder / "original.f32").open("xb") as audio, \
            (folder / "bars.gray").open("xb") as bars:
        for end, pause in [*cuts, (frames, 0)]:
            # Drop sensor frames inside the pause. The first accepted frame
            # defines the cumulative offset relative to the prior output end.
            first = EPOCH + (cursor + offset) * STEP
            until = EPOCH + (end + offset) * STEP
            shift = first - (EPOCH + cursor * STEP)
            visible = ids[cursor + offset:end + offset]
            if not np.all((visible.astype(np.int64) * STEP - shift) == np.arange(cursor, end) * STEP):
                raise ValueError("Video clock discontinuity")
            bits = ((visible[:, None] | 0x80000) >> np.arange(20)) & 1
            (np.stack((bits, 1 - bits), axis=1).astype("uint8") * 255).tofile(bars)

            # Copy the intersection of each 1024-frame microphone packet
            # and the active range. Never copy samples inside the pause.
            for pts in range(first - first % PACKET, until, PACKET):
                lo, hi = max(pts, first), min(pts + PACKET, until)
                if lo - shift - EPOCH != audio.tell() // 4:
                    raise ValueError("PCM clock discontinuity")
                if lo != pts or hi != pts + PACKET:
                    split_edges += 1
                source.seek((lo - EPOCH) * 4)
                audio.write(source.read((hi - lo) * 4))
            cursor, offset = end, offset + pause
    raw.unlink()
    return wall, split_edges


def oracle(frames, cuts):
    # Independent timeline built directly from the requested cuts.
    expected = np.arange(frames)
    for start, gap in cuts:
        expected[start:] += gap
    return expected


def reference_hash(expected):
    # Rebuild the useful PCM by indexing raw ticks, without the packet slicer.
    digest = hashlib.sha256()
    for start in range(0, len(expected), 300):
        ids = expected[start:start + 300]
        block = sync["reference"](int(ids[-1] - ids[0] + 1) * STEP, offset=int(ids[0]) * STEP)
        kept = block.reshape(-1, STEP)[ids - ids[0]]
        gains = np.array([4.0, .9, 2.4, 3.7, 1.0], dtype="<f4")
        kept *= gains[(ids // (2 * FPS)) % len(gains), None]
        digest.update(kept.astype("<f4").tobytes())
    return digest.hexdigest()


def video(path, expected, cuts):
    raw = uhd["run"]("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-stats_period", "10",
                     "-progress", path.with_suffix(".decode.progress"), "-threads:v", "8",
                     "-i", path, "-map", "0:v:0", "-vf", "scale=20:2:flags=neighbor",
                     "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "gray", "-")
    cells = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 2, 20)
    a, b = cells[:, 0], cells[:, 1]
    if not np.all(((a < 75) & (b > 180)) | ((a > 180) & (b < 75))):
        raise ValueError("Unreadable marker")
    words = (a > 128) @ (1 << np.arange(20))
    if not np.all(words >> 18 == 2):
        raise ValueError("Invalid marker prefix")
    ids = words & 262143
    if not np.array_equal(ids, expected):
        missing = np.setdiff1d(expected, ids)
        raise ValueError(f"Incorrect resumed frames, first missing {missing[:3]}, "
                         f"repeats {len(ids) - len(np.unique(ids))}")
    return dict(verified_frames=len(ids), missing=0, repeated=0, out_of_order=0,
                before_after=[[int(ids[i - 1]), int(ids[i])] for i, _ in cuts])


def sound(path, expected, cuts, aac):
    # Each frame gets its own expected signature from the raw wall-clock tick.
    lag, weak, peak, pcm_count = [], 0, 0, 0
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", path,
           "-map", "0:a:0", "-f", "f32le", "-"]
    with sp.Popen(cmd, stdout=sp.PIPE) as decoder:
        for start in range(0, len(expected), 300):
            ids = expected[start:start + 300]
            truth = sync["reference"](int(ids[-1] - ids[0] + 1) * STEP, offset=int(ids[0]) * STEP)
            truth = truth.reshape(-1, STEP)[ids - ids[0]].reshape(-1)
            data = decoder.stdout.read(len(ids) * STEP * 4)
            values = np.frombuffer(data, dtype="<f4")
            if not np.isfinite(values).all() or len(values) != len(truth):
                raise ValueError("PCM length or content invalid")
            pcm_count += len(values)
            peak = max(peak, float(np.max(np.abs(values))))
            weak += sync["correlate"](truth, values, len(ids), FPS, lag)
        if decoder.stdout.read(4096):
            raise ValueError("Unexpected tail")
    if decoder.returncode or weak or len(lag) != len(expected) or peak > 1 or (aac and peak >= 1):
        raise ValueError(f"Audio check failed, weak {weak}, peak {peak}")
    if any(lag):
        bad = next(i for i, value in enumerate(lag) if value)
        raise ValueError(f"Audio shift at frame {bad}: {lag[bad]} samples")
    return dict(samples=pcm_count, landmarks=len(lag), peak=peak, weak=weak,
                lag_samples=[min(lag), max(lag)], before_after=[[lag[i - 1], lag[i]] for i, _ in cuts])


def verify(folder, seconds, side, expected, cuts, pcm_sha, aac_sha):
    src = folder / (side + ".mov")
    copy = folder / ("copy-" + side + ".mov")
    log(seconds, side, "checking PTS, PCM and AAC")
    master = uhd["inspect"](src, side, seconds, "pcm_f32le")
    if master["audio_sha256"] != pcm_sha:
        raise ValueError("Original PCM changed")
    master["sound"] = sound(src, expected, cuts, False)
    uhd["run"]("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-n", "-i", src,
               "-i", folder / "checked.m4a", "-map", "0:v:0", "-map", "1:a:0", "-c", "copy", copy)
    delivery = uhd["inspect"](copy, side, seconds, "aac")
    if delivery["video_sha256"] != master["video_sha256"] or delivery["audio_sha256"] != aac_sha:
        raise ValueError("Mux changed encoded data")
    delivery["sound"] = sound(copy, expected, cuts, True)
    log(seconds, side, "decoding every image")
    images = video(copy, expected, cuts)
    log(seconds, side, "passed", images["verified_frames"], delivery["sound"]["lag_samples"])
    return dict(master=master, delivery=delivery, images=images)


def check(folder, seconds, gpu):
    frames = seconds * FPS
    cuts = schedule(frames)
    expected = oracle(frames, cuts)
    wall, edges = prepare(folder, seconds, cuts)
    log(seconds, "timeline", len(cuts), "pauses", wall, "raw ticks")
    uhd["encode_pair"](folder, seconds, gpu)
    audio = base["verified"](folder)
    source = uhd["source_stats"](folder, seconds)
    source["expected_sha256"] = reference_hash(expected)
    if source["expected_sha256"] != source["pcm_sha256"]:
        raise ValueError("Assembled PCM differs from the active ticks")
    aac = base["digest"](folder / "checked.m4a", "a")
    row = dict(seconds=seconds, reference=source, aac_sha256=aac, raw_ticks=wall,
               source_epoch_samples=EPOCH, split_packets=edges,
               pauses=[dict(resume_frame=i, omitted_ticks=gap) for i, gap in cuts], **audio)
    for side in ("V", "H"):
        row[side] = verify(folder, seconds, side, expected, cuts, source["pcm_sha256"], aac)
    return row


def controls(folder, gpu):
    """Introduce errors at the first resumed frame after an odd cut, preserving PTS."""
    import av
    seconds = 10
    cuts = schedule(seconds * FPS)
    expected = oracle(seconds * FPS, cuts)
    point = cuts[1][0]
    prepare(folder, seconds, cuts)
    uhd["encode_pair"](folder, seconds, gpu)
    src = folder / "H.mov"
    picture = folder / "repeated.mov"
    previous = None
    with av.open(str(src)) as original, av.open(str(picture), "w") as out:
        track = out.add_stream_from_template(original.streams.video[0])
        for i, pkt in enumerate(original.demux(video=0)):
            if pkt.dts is None:
                continue
            data = bytes(pkt)
            changed = av.Packet(previous if i == point else data)
            changed.pts, changed.dts, changed.duration = pkt.pts, pkt.dts, pkt.duration
            changed.time_base = pkt.time_base
            changed.stream = track
            out.mux(changed)
            previous = data
    try:
        video(picture, expected, cuts)
    except ValueError as exc:
        if f"first missing [{expected[point]}], repeats 1" not in str(exc):
            raise
    else:
        raise AssertionError("Resumed image repeat was not detected")
    raw = np.fromfile(folder / "original.f32", dtype="<f4")
    join = point * STEP
    shifts = []
    for offset in (-1, 1):
        changed = raw.copy()
        changed[join:join + STEP] = raw[join - offset:join + STEP - offset]
        shifted = folder / f"shift-{offset}.mov"
        sp.run(["ffmpeg", "-v", "error", "-xerror", "-n", "-i", folder / "V.mov",
                *map(str, base["RAW"]), "-i", "-", "-map", "0:v:0", "-map", "1:a:0",
                "-c:v", "copy", "-c:a", "pcm_f32le", shifted], check=True, input=changed.tobytes())
        try:
            sound(shifted, expected, cuts, False)
        except ValueError as exc:
            if str(exc) != f"Audio shift at frame {point}: {offset} samples":
                raise
            shifts.append(offset)
        else:
            raise AssertionError("Resumed audio shift was not detected")
    return dict(seconds=seconds, resume_frame=point, missing_raw_tick=int(expected[point]),
                detected_repeats=1, detected_audio_lags=shifts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", default="", help="Optional Vulkan GPU for 4K, e.g. NVIDIA")
    parser.add_argument("--seconds", type=int, nargs="+", choices=(10, 1800, 3600), default=[1800, 3600])
    parser.add_argument("--report", type=Path, help="New JSON path. Save after each completed pair.")
    parser.add_argument("--controls", action="store_true", help="Also inject resume faults on a 10 s pair.")
    args = parser.parse_args()
    checks = []
    if args.report and args.report.exists():
        raise FileExistsError(args.report)
    extra = {}
    if args.controls:
        with tempfile.TemporaryDirectory(prefix="appcam-negative-") as tmp:
            extra["controls"] = controls(Path(tmp) / "faults", args.gpu)
    for seconds in args.seconds:
        with tempfile.TemporaryDirectory(prefix="appcam-pause-") as tmp:
            if shutil.disk_usage(tmp).free < seconds * 20_000_000 + 1_000_000_000:
                raise OSError("Insufficient temporary storage")
            checks.append(check(Path(tmp) / str(seconds), seconds, args.gpu))
        report = json.dumps({**uhd["report"](checks), **extra}, indent=2)
        if args.report:
            with args.report.open("x" if len(checks) == 1 else "w", encoding="utf8", newline="\n") as file:
                file.write(report + "\n")
        log(seconds, "complete, temporary media removed")
    if not args.report:
        print(report)


if __name__ == "__main__":
    main()
