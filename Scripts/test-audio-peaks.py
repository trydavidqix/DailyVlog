"""Compare synthetic Float32 controls with the Swift test binary. No input media."""
import argparse
import hashlib
import json
from fractions import Fraction
from pathlib import Path
import runpy
import subprocess
import tempfile

import numpy as np


RATE = 48_000
reference = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))["reference"]


def signals(endurance=False):
    if endurance:
        # Sustained hot input with alternating quieter sections. Each pair of
        # seconds contains a level transition, independent of packet boundaries.
        x = reference(180 * RATE)
        envelope = np.array([4.0, 0.9, 2.4, 3.7, 1.0], dtype=np.float32)
        x.reshape(90, -1)[:] *= np.tile(envelope, 18)[:, None]
        yield "varying", x[:, None]
        return
    # Keep the original synthetic control for comparison against the 58 overs.
    yield "stress", (4 * reference(66 * RATE))[:, None]
    t = np.arange(8 * RATE) / RATE
    # Amplitude-modulated harmonics and quiet intervals, not a recorded voice.
    phase = 2 * np.pi * (147 * t + np.sin(t * 15))
    tone = np.sin(phase) + 0.4 * np.sin(2 * phase) + 0.2 * np.sin(6 * phase)
    envelope = (0.15 + 0.85 * np.sin(3 * np.pi * t) ** 2)
    soft = 0.27 * envelope * tone
    yield "soft", soft[:, None].astype("<f4")
    yield "tone", (0.99 * np.sin(2 * np.pi * 997 * t))[:, None].astype("<f4")
    # Left-only transients, alternating sustained levels and quiet passages.
    left = soft.copy()
    left[(t > 2) & (t < 3)] *= 2.7
    left *= 0.99 / np.max(np.abs(left))
    left[::11003] = 1
    right = np.roll(soft, 67) * 0.6
    yield "stereo", np.stack((left, right), axis=1).astype("<f4")
    # Alternating samples can conceal peaks between sample instants.
    yield "inter", (0.98 * np.tile([1, 1, -1, -1], len(t) // 4))[:, None].astype("<f4")


def db(x):
    return round(float(20 * np.log10(max(1e-12, x))), 3)


def rms(x):
    return np.sqrt(np.mean(np.square(x, dtype=np.float64)))


def peak4(x):
    # Approximation using FFmpeg's floating-point resampler, not a certified meter.
    peak = float(np.max(np.abs(x)))
    args = ["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(RATE), "-ac", str(x.shape[1]),
            "-i", "pipe:0", "-af", "aresample=192000:filter_size=64", "-f", "f32le", "pipe:1"]
    raw = subprocess.check_output(args, input=x.tobytes())
    return db(max(peak, float(np.max(np.abs(np.frombuffer(raw, dtype="<f4"))))))


def encode(path, pcm, strategy):
    channels = pcm.shape[1]
    codec = (["-c:a", "alac"] if strategy == "alac" else
             ["-c:a", "aac", "-b:a", f"{int(strategy) * channels}k"])
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(RATE),
                    "-ac", str(channels), "-i", "pipe:0", *codec, str(path)],
                   input=pcm.tobytes(), check=True)
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-xerror", "-i", str(path),
                                   "-f", "f32le", "pipe:1"])
    result = np.frombuffer(raw, dtype="<f4").reshape(-1, channels)
    if not np.isfinite(result).all() or not 0 <= len(result) - len(pcm) < 1024:
        raise ValueError("Invalid decode or duration")
    return result[:len(pcm)], len(result) - len(pcm)


def metrics(source, audio):
    x = source.astype(np.float64)
    scale = np.sum(audio * x) / np.sum(x * x)
    return dict(peak_dbfs=db(np.max(np.abs(audio))), peak4_db=peak4(audio),
                over=int(np.sum(np.abs(audio) >= 1)), change_db=db(rms(audio) / rms(x)),
                si_sdr_db=db(rms(scale * x) / max(1e-12, rms(audio - scale * x))))


def lag_bounds(source, audio):
    lags = []
    for center in range(800, len(source), 1600):
        search = audio[center - 384:center + 384, 0]
        token = source[center - 128:center + 128, 0]
        scores = np.correlate(search, token, mode="valid")
        best = int(scores.argmax())
        norm = np.linalg.norm(token) * np.linalg.norm(search[best:best + 256])
        if norm <= 0 or scores[best] < 0.65 * norm:
            raise ValueError(f"Weak marker near sample {center}")
        lags.append(best - 256)
    return [min(lags), max(lags)]


def check_mux(folder, audio, decoded, source):
    """Reuse the accepted AAC stream in two MOVs without recompressing video or audio."""
    sync = runpy.run_path(str(Path(__file__).with_name("test-sync.py")))
    seconds = len(source) // RATE
    run = sync["run"]

    def video_hash(path):
        return run("ffmpeg", "-v", "error", "-i", path, "-map", "0:v:0", "-c:v", "copy",
                   "-f", "hash", "-hash", "sha256", "-").decode().strip()

    for side, fps in [("H", 60), ("V", 30)]:
        video, size = sync["encode"](folder, side, seconds, fps, "clean", False, "avc")
        path = folder / ("copy-" + side + ".mov")
        run("ffmpeg", "-v", "error", "-nostdin", "-y", "-i", video, "-i", audio, "-map", "0:v:0",
            "-map", "1:a:0", "-c", "copy", path)
        digest = video_hash(path)
        if digest != video_hash(video):
            raise ValueError(f"{side}: changed video payload")
        info = json.loads(run("ffprobe", "-v", "error", "-show_entries",
                              "stream=codec_name,start_pts,time_base,duration_ts,nb_frames",
                              "-of", "json", path))
        v, a = info["streams"]
        if int(v["nb_frames"]) != seconds * fps or a["codec_name"] != "aac":
            raise ValueError("Unexpected output tracks")
        for track in (v, a):
            if track["start_pts"] != 0 or track["duration_ts"] * Fraction(track["time_base"]) != seconds:
                raise ValueError(f"{side}: timeline mismatch")
        raw = run("ffmpeg", "-v", "error", "-xerror", "-i", path, "-map", "0:a:0", "-f", "f32le", "-")
        samples = np.frombuffer(raw, dtype="<f4")
        if not np.array_equal(samples, decoded[:, 0]):
            raise ValueError(f"{side}: changed decoded AAC")
        yield dict(side=side, fps=fps, size=size, frames=int(v["nb_frames"]), seconds=seconds,
                   video_hash=digest, pcm_sha256=hashlib.sha256(raw).hexdigest())


MODES = ("current", "fixed", "linear", "linked", "linked45", "transient", "measured", "verified")


def compare(command, cases=None, modes=MODES, endurance=False):
    with tempfile.TemporaryDirectory(prefix="appcam-levels-") as tmp:
        path = Path(tmp) / "signal.m4a"
        for name, source in signals(endurance):
            if cases and name not in cases:
                continue
            if np.max(np.abs(source)) > 1:
                raise ValueError("Control outside full scale")
            for mode in modes:
                if mode in ("measured", "verified"):
                    # Offline only. Apply one gain to the whole take, shared by both channels.
                    # Never increase low signals. Reserve room for the lossy encode.
                    target = -3.5 if mode == "measured" else -1.2
                    gain_db = min(0.0, target - peak4(source))
                    pcm = source * np.float32(10 ** (gain_db / 20))
                else:
                    raw = subprocess.check_output([*command, "filter", mode, str(source.shape[1])],
                                                  input=source.tobytes())
                    pcm = np.frombuffer(raw, dtype="<f4").reshape(source.shape)
                if name == "soft" and mode in ("current", "linked", "linked45", "transient", "measured", "verified"):
                    if not np.array_equal(source, pcm):
                        raise ValueError("Unexpected change to quiet signal")
                if name == "stereo":
                    error = source[:, 0] * pcm[:, 1] - source[:, 1] * pcm[:, 0]
                    if np.max(np.abs(error)) > 1e-6:
                        raise ValueError("Stereo gains diverged")
                pre = metrics(source, pcm)
                for strategy in (("160",) if endurance else ("96", "160", "alac")):
                    attempt = pcm
                    trace = []
                    for _ in range(4):
                        audio, tail = encode(path, attempt, strategy)
                        post = metrics(source, audio)
                        if mode != "verified":
                            break
                        trace.append(post["peak4_db"])
                        if post["peak4_db"] <= -1.0 and post["over"] == 0:
                            break
                        # Go back to the original Float32 input. Never transcode AAC to AAC.
                        adjustment = -1.4 - post["peak4_db"]
                        attempt = source * np.float32(10 ** ((db(rms(attempt) / rms(source)) + adjustment) / 20))
                    else:
                        raise ValueError("No safe encoded peak within the pass limit")
                    report = dict(signal=name, filter=mode, codec=strategy, channels=source.shape[1],
                                  frames=len(source), pre=pre if attempt is pcm else metrics(source, attempt),
                                  post=post, tail=tail, bytes=path.stat().st_size)
                    if trace:
                        report["attempts_db"] = trace
                    if name in ("stress", "varying"):
                        report["lag"] = lag_bounds(source, audio)
                    if mode == "verified" and endurance:
                        report["mov"] = list(check_mux(Path(tmp), path, audio, source))
                    print(json.dumps(report), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--levels", type=Path, required=True, help="Compiled TestAudioLevels executable")
    signal = parser.add_mutually_exclusive_group()
    signal.add_argument("--endurance", action="store_true", help="Three minutes of varying levels, AAC 160k.")
    signal.add_argument("--case", action="append", choices=["stress", "tone", "soft", "stereo", "inter"])
    parser.add_argument("--mode", action="append", choices=MODES)
    args = parser.parse_args()
    compare([str(args.levels.resolve())], args.case, args.mode or MODES, args.endurance)
