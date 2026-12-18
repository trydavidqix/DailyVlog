#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/appcam-device.XXXXXX")"
output="${RUNNER_TEMP:-$work}/AppCamOutput"
mkdir -p "$output"
if [[ -e "$output/AppCam-unsigned.ipa" ]]; then
    echo "IPA already exists in $output" >&2
    exit 1
fi

xcodebuild -quiet -jobs 2 -project AppCam.xcodeproj -scheme AppCam -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$work/DerivedData" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO build

product="$work/DerivedData/Build/Products/Release-iphoneos/AppCam.app"
app="$work/Payload/AppCam.app"
mkdir "$work/Payload"
ditto --noextattr --norsrc "$product" "$app"
test -x "$app/AppCam"
test -s "$app/Assets.car"
cmp Resources/ThirdPartyNotices.txt "$app/ThirdPartyNotices.txt"
plutil -lint -- "$app/Info.plist" "$app/PrivacyInfo.xcprivacy"
test "$(xcrun lipo -archs "$app/AppCam")" = arm64
xcrun vtool -show-build "$app/AppCam" | tee "$work/platform.txt"
grep -Eq 'platform[[:space:]]+IOS[[:space:]]*$' "$work/platform.txt"
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
if codesign --display "$app/AppCam" 2>/dev/null; then
    echo 'Unexpected signature on device executable' >&2
    exit 1
fi

ipa="$output/AppCam-unsigned.ipa"
ditto -c -k --noextattr --norsrc --keepParent "$work/Payload" "$ipa"
python3 Scripts/verify-ipa.py "$ipa"
(
    cd "$output"
    shasum -a 256 AppCam-unsigned.ipa | tee AppCam-unsigned.ipa.sha256
    {
        printf 'Source %s\n' "${GITHUB_SHA:-local}"
        printf 'Run %s, attempt %s\n' "${GITHUB_RUN_ID:-local}" "${GITHUB_RUN_ATTEMPT:-1}"
        xcodebuild -version
        printf 'iPhoneOS SDK %s\n' "$(xcrun --sdk iphoneos --show-sdk-version)"
        cat "$work/platform.txt"
        cat AppCam-unsigned.ipa.sha256
    } > Build.txt
)
echo "IPA: $ipa"
