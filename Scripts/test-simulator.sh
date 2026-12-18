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
    # The summary keeps one message per test. Print every failure message.
    if xcrun xcresulttool get test-results tests --path "$result" > "$work/tests.json" 2>/dev/null; then
        python3 - "$work/tests.json" <<'TREE' || true
import json
import sys

with open(sys.argv[1]) as source:
    tree = json.load(source)

def walk(node, path):
    name = node.get("name", "")
    children = node.get("children", [])
    if node.get("nodeType") == "Test Case" and node.get("result") == "Failed":
        print("FAILED " + "/".join(path + [name]))
        for child in children:
            if child.get("nodeType") == "Failure Message":
                print("  - " + child.get("name", ""))
    inner = path + [name] if node.get("nodeType") in ("Test Suite", "Unit test bundle") else path
    for child in children:
        walk(child, inner)

for node in tree.get("testNodes", []):
    walk(node, [])
TREE
    fi
    if [[ "$status" == 0 ]]; then
        python3 - "$work/summary.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as source:
    result = json.load(source)
if result.get("failedTests", 0) or not result.get("passedTests", 0):
    sys.exit("The iOS suite failed or no test passed.")
PY
    fi
elif [[ "$status" == 0 ]]; then
    echo 'No XCTest result bundle was produced.' >&2
    exit 1
fi
exit "$status"
