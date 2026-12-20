"""Offline UHD + portrait HD ProRes LT endurance tests. Only synthetic media.

Requires FFmpeg, ffprobe, NumPy and PyAV. Use --seconds 10 for a smoke test
and --controls to check detection of repeated frames and an audio offset.
"""
import argparse
import hashlib
import json
from fractions import Fraction
from pathlib import Path
import runpy
import subprocess as sp
import shutil
import tempfile
import time

import numpy as np


base = runpy.run_path(str(Path(__file__).with_name("test-endurance.py")))
sync, run, log = base["sync"], base["run"], base["log"]
RATE, FPS = sync["RATE"], 30
SIZES = {"H": (3840, 2160), "V": (1080, 1920)}


def prepare(folder, seconds):
    folder.mkdir()
    with (folder / "original.f32").open("xb") as file:
        for i in range(0, seconds, 10):
            block = sync["reference"](10 * RATE, offset=i * RATE)
            block.reshape(5, -1)[:] *= np.array([4.0, 0.9, 2.4, 3.7, 1.0], dtype=np.float32)[:, None]
            block.astype("<f4").tofile(file)
    ids = np.arange(seconds * FPS, dtype=np.uint32)
    if len(ids) > 262144:
        raise ValueError("Too many frames")
    bits = ((ids[:, None] | 0x80000) >> np.arange(20)) & 1
    bars = np.stack((bits, 1 - bits), axis=1).astype("uint8") * 255
    bars.tofile(folder / "bars.gray")


def encoder_command(folder, seconds, side, gpu):
    w, h = SIZES[side]
    dest = folder / (side + ".mov")
    log(seconds, side, "encoding", w, h)
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-xerror", "-n", "-stats_period", "10",
           "-progress", str(folder / (side + ".progress"))]
    if gpu:
        cmd += ["-init_hw_device", "vulkan=gpu:" + gpu, "-filter_hw_device", "gpu"]
        vf = f"format=yuv422p10le,hwupload,scale_vulkan=w={w}:h={h}:scaler=nearest,setsar=1"
        encoder = ["-c:v", "prores_ks_vulkan", "-async_depth", "4"]
    else:
        vf = f"scale={w}:{h}:flags=neighbor,setsar=1,format=yuv422p10le"
        encoder = ["-c:v", "prores_aw", "-threads:v", "6"]
    cmd += ["-f", "rawvideo", "-pixel_format", "gray", "-video_size", "20x2", "-framerate", str(FPS),
            "-i", str(folder / "bars.gray"), *map(str, base["RAW"]), "-i", str(folder / "original.f32"),
            "-vf", vf, "-fps_mode", "passthrough", *encoder, "-profile:v", "1",
            "-video_track_timescale", "60000", "-c:a", "pcm_f32le", str(dest)]
    return cmd


def encode_pair(folder, seconds, gpu):
    # A worker blocked in subprocess.run can keep the other encoder alive
    # after Ctrl+C. Own both handles here and release them before temp cleanup.
    children = {}
    try:
        for side in SIZES:
            cmd = encoder_command(folder, seconds, side, gpu if side == "H" else "")
            children[side] = sp.Popen(cmd)
        waiting = set(children)
        while waiting:
            for side in tuple(waiting):
                child = children[side]
                status = child.poll()
                if status is None:
                    continue
                if status:
                    raise sp.CalledProcessError(status, child.args)
                waiting.remove(side)
            if waiting:
                time.sleep(0.1)
    finally:
        for child in children.values():
            if child.poll() is None:
                child.terminate()
        for child in children.values():
            try:
                child.wait(timeout=5)
            except sp.TimeoutExpired:
                child.kill()
                child.wait()
    for side in SIZES:
        dest = folder / (side + ".mov")
        base["check_master"](dest, seconds, FPS)
        log(seconds, side, "encoded", dest.stat().st_size)


def inspect(path, side, seconds, codec):
    """Walk both packet streams once, checking *every* timestamp and payload."""
    import av
    with av.open(str(path)) as movie:
        video, sound = movie.streams
        if not (video.type == "video" and video.codec_context.name == "prores"
                and video.codec_context.codec_tag == "apcs" and video.profile == "LT"
                and (video.codec_context.width, video.codec_context.height) == SIZES[side] and video.frames == seconds * FPS
                and video.average_rate == FPS and video.codec_context.format.name == "yuv422p10le"
                and sound.type == "audio" and sound.codec_context.name == codec
                and sound.codec_context.sample_rate == RATE and sound.codec_context.channels == 1 and sound.time_base == Fraction(1, RATE)):
            raise ValueError(f"{path.name}: track format or dimensions changed")
        for track in (video, sound):
            if track.start_time != 0 or track.duration * track.time_base != seconds:
                raise ValueError(f"{path.name}: incorrect start or end time")
        tick = Fraction(1, FPS) / video.time_base
        if tick.denominator != 1:
            raise ValueError("Non-integral video clock")
        frames = packets = 0
        cursor = -1024 if codec == "aac" else 0
        vhash, ahash = hashlib.sha256(), hashlib.sha256()
        for packet in movie.demux():
            if not packet.size:
                continue
            if packet.is_corrupt or packet.dts != packet.pts or packet.duration <= 0:
                raise ValueError(f"{path.name}: bad packet near frame {frames}")
            if packet.stream.index == video.index:
                if packet.pts != frames * tick.numerator or packet.duration != tick.numerator:
                    raise ValueError(f"{path.name}: video PTS gap or overlap at {frames}")
                frames += 1
                vhash.update(packet)
            else:
                if packet.pts != cursor or (codec == "pcm_f32le" and packet.size != packet.duration * 4):
                    raise ValueError(f"{path.name}: audio PTS gap or overlap at {cursor}")
                packets += 1
                cursor += packet.duration
                ahash.update(packet)
        padding = cursor - RATE * seconds
        if frames != seconds * FPS or not 0 <= padding < (1024 if codec == "aac" else 1):
            raise ValueError(f"{path.name}: truncated or excess data")
        return dict(video_sha256=vhash.hexdigest(), audio_sha256=ahash.hexdigest(),
                    format=video.codec_context.codec_tag, pixel_format=video.codec_context.format.name,
                    frames=frames, fps=FPS, size=SIZES[side], audio_packets=packets,
                    audio_codec=codec, audio_presentation_start_pts=sound.start_time, audio_padding=padding, pts_faults=0,
                    encoder=video.metadata.get("encoder"), bytes=path.stat().st_size)


def check_images(path, seconds, side):
    # All compressed images are decoded in full. Read the centre of each
    # marker cell after decoding rather than moving entire 4K planes to Python.
    raw = run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-stats_period", "10",
              "-progress", path.with_suffix(".decode.progress"), "-threads:v", "8",
              "-i", path, "-map", "0:v:0", "-vf", "scale=20:2:flags=neighbor",
              "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt", "gray", "-")
    cells = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 2, 20)
    first, second = cells[:, 0], cells[:, 1]
    if not np.all(((first < 75) & (second > 180)) | ((first > 180) & (second < 75))):
        raise ValueError(f"{side}: unreadable marker")
    words = (first > 128) @ (1 << np.arange(20))
    if not np.all(words >> 18 == 2):
        raise ValueError(f"{side}: invalid marker prefix")
    ids = words & 262143
    expected = seconds * FPS
    if not np.array_equal(ids, np.arange(expected)):
        missing = np.setdiff1d(np.arange(expected), ids)
        raise ValueError(f"{side}: {len(missing)} missing, {len(ids)-len(np.unique(ids))} repeated, "
                         f"first missing {missing[:8]}, or ordering error")
    return dict(verified_frames=len(ids), first=list(map(int, ids[:3])), last=list(map(int, ids[-3:])),
                missing=0, repeated=0, out_of_order=0)


def check_sound(path, seconds, aac):
    peak, samples, weak, lags = sync["measure_sound"](path, seconds, FPS)
    if (weak or len(lags) != seconds * FPS or min(lags) != 0 or max(lags) != 0
            or samples != seconds * RATE or peak > 1 or (aac and peak >= 1)):
        raise ValueError(f"{path.name}: unexpected audio {samples}, {peak}, weak={weak}, "
                         f"lag range={min(lags, default=None)}..{max(lags, default=None)}")
    return dict(samples=samples, landmarks=len(lags), weak=weak, lag_samples=[min(lags), max(lags)],
                sample_peak=peak, first_lag=lags[0], last_lag=lags[-1])


def verify_side(folder, seconds, side, pcm_sha, aac_sha):
    original = folder / (side + ".mov")
    copy = folder / ("copy-" + side + ".mov")
    log(seconds, side, "checking original PCM and PTS")
    master = inspect(original, side, seconds, "pcm_f32le")
    if master["audio_sha256"] != pcm_sha:
        raise ValueError("PCM changed")
    master["sound"] = check_sound(original, seconds, False)
    log(seconds, side, "muxing checked AAC")
    run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-n", "-i", original,
        "-i", folder / "checked.m4a", "-map", "0:v:0", "-map", "1:a:0", "-c", "copy", copy)
    delivery = inspect(copy, side, seconds, "aac")
    if delivery["video_sha256"] != master["video_sha256"] or delivery["audio_sha256"] != aac_sha:
        raise ValueError("Packet contents changed in mux")
    delivery["sound"] = check_sound(copy, seconds, True)
    log(seconds, side, "decoding and identifying every image")
    images = check_images(copy, seconds, side)
    log(seconds, side, "passed", images, delivery["sound"])
    return dict(master=master, delivery=delivery, images=images)


def source_stats(folder, seconds):
    count = at_limit = over = 0
    digest = hashlib.sha256()
    with (folder / "original.f32").open("rb") as file:
        while chunk := file.read(4 * RATE * 10):
            digest.update(chunk)
            magnitude = np.abs(np.frombuffer(chunk, dtype="<f4"))
            if not np.all(np.isfinite(magnitude)):
                raise ValueError("Invalid source sample")
            count += len(magnitude)
            at_limit += int((magnitude == 1).sum())
            over += int((magnitude > 1).sum())
    if count != seconds * RATE or over:
        raise ValueError("Invalid Float32 reference")
    return dict(samples=count, pcm_sha256=digest.hexdigest(), at_full_scale=at_limit, above_full_scale=over)


def pair(folder, seconds, audio):
    original = source_stats(folder, seconds)
    aac_sha = base["digest"](folder / "checked.m4a", "a")
    if audio["attempts"][-1]["decoded_peak4_db"] > -1:
        raise ValueError("AAC did not meet peak target")
    result = dict(seconds=seconds, reference=original, aac_sha256=aac_sha, **audio)
    for side in ("V", "H"):
        result[side] = verify_side(folder, seconds, side, original["pcm_sha256"], aac_sha)
    return result


def report(checks):
    import av
    return dict(offline=True, ffmpeg=run("ffmpeg", "-version").decode().splitlines()[0],
                pyav=av.__version__, rate=RATE, channels=1, master="pcm_f32le", export="aac",
                target_bps=160000, peak_ceiling_db=-1.0, marker_bits=18, checks=checks)


def negative_controls(folder):
    """Corrupt only disposable copies. Preserve packet counts, duration and timestamps."""
    import av
    src = folder / "copy-H.mov"
    with av.open(str(src)) as original:
        packets = iter(original.demux(video=0))
        first = [bytes(next(packets)) for _ in range(3)]
    duplicate = folder / "duplicate-start.mov"
    with av.open(str(src)) as original, av.open(str(duplicate), "w") as out:
        track = out.add_stream_from_template(original.streams.video[0])
        for i, packet in enumerate(original.demux(video=0)):
            if packet.dts is None:
                continue
            new = av.Packet(first[2] if i < 2 else bytes(packet))
            new.pts, new.dts, new.duration = packet.pts, packet.dts, packet.duration
            new.time_base = packet.time_base
            new.stream = track
            out.mux(new)
    try:
        check_images(duplicate, 10, "H")
    except ValueError as exc:
        if "2 missing, 2 repeated, first missing [0 1]" not in str(exc):
            raise
    else:
        raise AssertionError("Undetected first-frame loss")

    late = folder / "late-1.mov"
    run("ffmpeg", "-v", "error", "-nostdin", "-xerror", "-i", folder / "V.mov",
        "-map", "0:v", "-map", "0:a", "-c:v", "copy", "-af",
        "adelay=1S,atrim=end_sample=480000", "-c:a", "pcm_f32le", "-n", late)
    try:
        check_sound(late, 10, False)
    except ValueError as exc:
        if "lag range=1..1" not in str(exc):
            raise
    else:
        raise AssertionError("Undetected audio offset")
    return dict(seconds=10, missing_detected=[0, 1], repeated_detected=2, lag_detected_samples=1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gpu", default="", help="Optional Vulkan device substring for the 4K encode, e.g. NVIDIA")
    parser.add_argument("--seconds", choices=(10, 1800, 3600), type=int, nargs="+", default=[1800, 3600])
    parser.add_argument("--temp", type=Path, help="Parent for the new temporary folder")
    parser.add_argument("--controls", action="store_true", help="Run negative controls on a 10 s pair.")
    args = parser.parse_args()
    if args.controls and 10 not in args.seconds:
        args.seconds = [10, *args.seconds]
    controls = None
    checks = []
    for seconds in args.seconds:
        with tempfile.TemporaryDirectory(dir=args.temp, prefix="appcam-uhd-") as tmp:
            folder = Path(tmp) / str(seconds)
            if shutil.disk_usage(tmp).free < seconds * 20_000_000 + 1_000_000_000:
                raise OSError("Insufficient space for full-resolution test copies")
            prepare(folder, seconds)
            encode_pair(folder, seconds, args.gpu)
            audio = base["verified"](folder)
            checks.append(pair(folder, seconds, audio))
            if args.controls and seconds == 10:
                controls = negative_controls(folder)
    result = report(checks)
    if controls:
        result["controls"] = controls
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
