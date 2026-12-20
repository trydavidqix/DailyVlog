#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/appcam-tests.XXXXXX")"
xcrun simctl list devices available --json > "$work/devices.json"
sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"
device="$(python3 - "$work/devices.json" "$sdk" <<'PY'
import json
import re
import sys

sdk = tuple(map(int, sys.argv[2].split(".")[:2]))
with open(sys.argv[1]) as source:
    devices = json.load(source)["devices"]
options = []
for runtime, entries in devices.items():
    match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    if not (17, 0) <= version <= sdk:
        continue
    for device in entries:
        name = device["name"]
        if device.get("isAvailable", True) and name.startswith("iPhone "):
            options.append((name == "iPhone 16 Pro", version, name.endswith(" Pro"), name, device["udid"]))
if not options:
    sys.exit("No installed iPhone simulator compatible with the selected Xcode.")
_, version, _, name, udid = max(options)
print(f"Testing {name} on iOS {version[0]}.{version[1]}", file=sys.stderr)
print(udid)
PY
)"

result="$work/AppCam.xcresult"
status=0
xcodebuild -quiet -project AppCam.xcodeproj -scheme AppCam -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" -destination-timeout 60 \
    -derivedDataPath "$work/DerivedData" -resultBundlePath "$result" \
    -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
    ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO test || status=$?

if [[ -d "$result" ]]; then
    xcrun xcresulttool get test-results summary --path "$result" > "$work/summary.json"
    cat "$work/summary.json"
    xcrun xcresulttool get test-results tests --path "$result" > "$work/tests.json"
    python3 - "$work/summary.json" "$work/tests.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as source:
    summary = json.load(source)
with open(sys.argv[2]) as source:
    tree = json.load(source)

# Device-independent iOS cases only. The macOS ProRes bench runs separately.
required = {
    "PairRecorderTests/testSimultaneousMoviesAtNonzeroTime",
    "PairRecorderTests/testPCMContinuityAfterTrimmingOneSampleOverlap",
    "PairRecorderTests/testPauseAfterOddTickPreservesEncoderPhaseAndVoice",
    "PairRecorderTests/testRepeatedPausesPreserveMixedCadenceAndAudio",
    "PairRecorderTests/testStopWhilePausedUsesLastCommittedBoundary",
    "PairRecorderTests/testVideoToolboxPassthroughPreservesIndependentTimestampsAndAudio",
    "SyncProbeTests/testSignedLagAndMissingMarkers",
    "SyncProbeTests/testFrameIdentityRejectsSameParityRepeatAndMissingStart",
    "SyncProbeTests/testPCMAccountingDoesNotCancelOppositeErrors",
    "GeometryTests/testSyncMarkersStayInsideBothCropsAtEveryRotation",
    "PairRecorderTests/testLiveWriterMaintainsIndependentRealSamplesAndSharedAudio",
    "PairRecorderTests/testPauseCompensatesBothTimestampsAndSharedPCM",
    "PairRecorderTests/testUnreadableReceiptCannotConfirmPhotosOrHideDeletionWarning",
    "PairRecorderTests/testLibraryIsolatesCorruptLegacyIndexAndKeepsOrphan",
    "PairRecorderTests/testProjectStoreOnlyPublishesDurableChanges",
    "PairRecorderTests/testProjectStorePreservesInvalidBytes",
    "PairRecorderTests/testSignalLossOnlyRestoresSDRInIdlePreview",
    "GeometryTests/testFirstPairUsesActual4KCropAndConsentForThatSideOnly",
    "ProjectBookTests/testResetTrimOnlyChangesTheSelectedPartAfterReopening",
    "ProjectBookTests/testHiddenTakesLeaveSelectionAndInvalidateDeletion",
    "TakeTests/testFailedProResStartDoesNotOpenALowerPart",
    "TakeTests/testOriginalExportRequiresConsentAndPreservesUncertainty",
    "TakeTests/testOriginalExportKeepsEachResultAndNeverRepeatsSuccess",
}
seen = {}

def walk(node, suite=""):
    name = node.get("name", "")
    kind = node.get("nodeType")
    if kind == "Test Suite":
        suite = name
    if kind == "Test Case":
        identifier = node.get("nodeIdentifier") or (suite + "/" + name)
        key = "/".join(identifier.split("/")[-2:]).split(".")[-1].removesuffix("()")
        status = node.get("result", "Unknown")
        seen.setdefault(key, set()).add(status)
        if status != "Passed":
            print(status, key)
            for child in node.get("children", []):
                if child.get("nodeType") == "Failure Message":
                    print("  - " + child.get("name", ""))
    for child in node.get("children", []):
        walk(child, suite)

for node in tree["testNodes"]:
    walk(node)
if summary.get("failedTests") != 0 or any("Failed" in states for states in seen.values()):
    sys.exit("iOS tests failed or the result summary is invalid.")
missing = sorted(required - seen.keys())
incomplete = sorted(key for key in required & seen.keys() if seen[key] != {"Passed"})
if missing or incomplete or summary.get("passedTests", 0) < len(required):
    sys.exit(f"Incomplete simulator run. Missing {missing}. Not passed {incomplete}.")
print(f"iOS simulator: {len(required)} required cases passed. Skipped overall: {summary.get('skippedTests', 0)}.")
PY
elif [[ "$status" == 0 ]]; then
    echo 'No XCTest result bundle was produced.' >&2
    exit 1
fi
exit "$status"
