"""Stage the synthetic AVFoundation recorder suite outside the iPhone app."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppCamRecorderTests",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "AppCam"),
        .testTarget(name: "RecorderTests", dependencies: ["AppCam"])
    ]
)
"""
REQUIRED = {
    "testSimultaneousMoviesAtNonzeroTime",
    "testPreviewCoalescesDrawsWithoutHoldingStaleFrames",
    "testPairPreviewKeepsContextOutsideRecordedCrop",
    "testHDLandscapeFromUprightSensorHasNoBlackColumns",
    "testPCMContinuityAfterTrimmingOneSampleOverlap",
    "testPauseAfterOddTickPreservesEncoderPhaseAndVoice",
    "testRepeatedPausesPreserveMixedCadenceAndAudio",
    "testStopWhilePausedUsesLastCommittedBoundary",
    "testVideoToolboxPassthroughPreservesIndependentTimestampsAndAudio",
    "testLiveWriterMaintainsIndependentRealSamplesAndSharedAudio",
    "testPauseCompensatesBothTimestampsAndSharedPCM",
    "testProResStartupBurstPreservesEveryPTSThroughImmediateStop",
    "testVerticalHQPortraitBurst",
    "testDualLTLandscapeAndPortraitBurst",
    "testDualLTResumesWithMicrophonePacketsAcrossBothBoundaries",
}


def stage(folder):
    sources = folder / "Sources/AppCam"
    tests = folder / "Tests/RecorderTests"
    sources.mkdir(parents=True)
    tests.mkdir(parents=True)
    (folder / "Package.swift").write_text(PACKAGE, encoding="utf-8")
    inputs = sorted((ROOT / "Core").glob("*.swift"))
    inputs += sorted((ROOT / "App/Recording").glob("*.swift"))
    inputs.append(ROOT / "App/FramePipeline/ImagePipeline.swift")
    if len({file.name for file in inputs}) != len(inputs):
        sys.exit("Duplicate source name in the recorder target.")
    for file in inputs:
        shutil.copyfile(file, sources / file.name)
    # The first three definitions are shared with on-device diagnostics.
    # Exclude the report cache, camera session, UIKit and the device-only UI.
    diagnostic = (ROOT / "App/Diagnostics/CameraTrial.swift").read_text(encoding="utf-8")
    start = diagnostic.index("enum VideoSampleTimes {")
    end = diagnostic.index("struct TrialReport:", start)
    shared = diagnostic[start:end]
    if "struct TrialTrack:" not in shared or "struct TrialResult:" not in shared:
        sys.exit("Review the shared diagnostic definitions before staging.")
    support = sources / "TrialSupport.swift"
    support.write_text("import AVFoundation\n\n" + shared, encoding="utf-8")
    inputs.append(support)
    case = tests / "PairRecorderTests.swift"
    shutil.copyfile(ROOT / "Tests/DeviceTests" / case.name, case)
    probe = tests / "SyncProbeTests.swift"
    shutil.copyfile(ROOT / "Tests/CoreTests" / probe.name, probe)
    text = case.read_text(encoding="utf-8")
    if not all("func " + name + "(" in text for name in REQUIRED):
        sys.exit("Missing required synthetic recorder test.")
    manifest = subprocess.check_output(["swift", "package", "describe", "--type", "json"], cwd=folder)
    targets = {target["name"]: set(target["sources"]) for target in json.loads(manifest)["targets"]}
    expected = {"AppCam": {file.name for file in inputs}, "RecorderTests": {case.name, probe.name}}
    if targets != expected:
        sys.exit("Unexpected sources in the staged package.")
    subprocess.run(["swiftc", "-frontend", "-parse", *sorted(sources.glob("*.swift")), case, probe],
                   cwd=folder, check=True)
    print(f"Staged {len(inputs)} sources, {case.name} and {probe.name}. Manifest and syntax only.", flush=True)


def run_tests(folder, long=False, levels=False):
    env = dict(os.environ, CFFIXED_USER_HOME=str(folder), TMPDIR=str(folder))
    env["APPCAM_LONG_SYNC"] = "1" if long else "0"
    env["APPCAM_LEVELS"] = "1" if levels else "0"
    result = subprocess.run(["swift", "test", "--scratch-path", str(folder / "spm"),
                             "--filter", "PairRecorderTests"], cwd=folder, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(result.stdout)
    result.check_returncode()
    if long:
        for seconds in (65, 66):
            if f"APPCAM_OFFLINE_SYNC frames={seconds * 30} rate=48000 pcm={seconds * 48000}" not in result.stdout:
                sys.exit(f"Missing evidence for the {seconds} second recorder run.")
    if levels:
        for mode in ("false", "true"):
            if f"APPCAM_LEVELS frames=1980 gain=4 voice={mode}" not in result.stdout:
                sys.exit(f"Missing evidence for the full-scale test, voice={mode}.")
    passed = set()
    for line in result.stdout.splitlines():
        if line.startswith("Test Case ") and "PairRecorderTests" in line:
            if " skipped " in line:
                sys.exit("Incomplete recorder run. A case was skipped.")
            if " passed " in line:
                passed.update(re.findall(r"\btest\w+", line))
    if REQUIRED - passed:
        sys.exit("Recorder results unconfirmed for " + ", ".join(sorted(REQUIRED - passed)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--levels", action="store_true", help="Compare 66 s full-scale signals with voice off and on.")
    mode.add_argument("--long", action="store_true", help="Include the offline 65 and 66 second HD pairs.")
    mode.add_argument("--prepare-only", action="store_true", help="Check staging without running XCTest.")
    args = parser.parse_args()
    if not args.prepare_only and sys.platform != "darwin":
        sys.exit("The recorder suite requires macOS and Metal. Use --prepare-only to check staging.")
    with tempfile.TemporaryDirectory(prefix="appcam-recorder-") as directory:
        stage(Path(directory))
        if not args.prepare_only:
            run_tests(Path(directory), long=args.long, levels=args.levels)
