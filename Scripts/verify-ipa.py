"""Check the unsigned Daily Vlog device package and its stable update identity."""

import hashlib
import plistlib
import stat
import struct
import sys
import zipfile
from pathlib import Path, PurePosixPath


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify_binary(binary):
    # A thin arm64 executable must target iOS (platform 2), not Simulator (7).
    header = struct.unpack_from("<8I", binary)
    magic, cpu, _, kind, count, size, _, _ = header
    require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 2), "Expected an arm64 Mach-O executable")
    end = 32 + size
    require(32 < end <= len(binary), "Invalid command area")
    pos = 32
    platforms = []
    for _ in range(count):
        command, length = struct.unpack_from("<II", binary, pos)
        require(length >= 8 and pos + length <= end, "Invalid command size")
        require(command != 0x1D, "Executable still has a code signature")
        if command == 0x32:
            require(length >= 24, "Incomplete build version")
            platforms.append(struct.unpack_from("<I", binary, pos + 8)[0])
        pos += length
    require(pos == end and platforms == [2], "Expected the iPhoneOS platform")


def verify(path):
    require(0 < path.stat().st_size <= 16 * 1024 * 1024, "IPA outside expected size or artifact limit")
    root = "Payload/AppCam.app/"
    resources = Path(__file__).resolve().parents[1] / "Resources"
    with zipfile.ZipFile(path) as archive:
        files = archive.infolist()
        require(len(files) == len(set(archive.namelist())), "Duplicate entry")
        require(sum(f.file_size for f in files) <= 64 * 1024 * 1024, "Unexpected unpacked size")
        for entry in files:
            name = entry.filename
            parts = PurePosixPath(name).parts
            require(name == "Payload/" or name.startswith(root), "Unexpected file outside AppCam")
            require(".." not in parts and "\\" not in name, "Invalid path")
            require(not stat.S_ISLNK(entry.external_attr >> 16), "Unexpected symbolic link")
            require("_CodeSignature" not in parts and not name.endswith(".mobileprovision"),
                    "Signing data found")
        require(archive.testzip() is None, "Damaged IPA")
        info = plistlib.loads(archive.read(root + "Info.plist"))
        require(info["CFBundleExecutable"] == "AppCam" and info["CFBundlePackageType"] == "APPL",
                "Unexpected app type or executable")
        require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"] and 1 in info["UIDeviceFamily"],
                "Not an iPhone app")
        require(info["CFBundleIdentifier"] == "dev.appcam.ios", "Unexpected bundle identifier")
        if info["CFBundleShortVersionString"] not in ("0.1.0", "0.2.0"):
            require(info.get("CFBundleDisplayName") == "Daily Vlog", "Incorrect display name")
            icon = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
            require(icon.get("CFBundleIconName") == "AppIcon", "Missing primary app icon")
            require(any(name.startswith(root + "AppIcon") and name.endswith(".png")
                        for name in archive.namelist()), "Missing compiled app icon")
        require(archive.getinfo(root + "AppCam").external_attr >> 16 & 0o111, "Missing execute bit")
        verify_binary(archive.read(root + "AppCam"))
        require(archive.getinfo(root + "Assets.car").file_size > 0, "Empty assets")
        require(archive.read(root + "ThirdPartyNotices.txt") == (resources / "ThirdPartyNotices.txt").read_bytes(),
                "Missing or changed license text")
        privacy = plistlib.loads(archive.read(root + "PrivacyInfo.xcprivacy"))
        require(privacy == plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes()),
                "Privacy manifest changed")
        required = {"UserDefaults": {"CA92.1"}, "DiskSpace": {"E174.1", "85F4.1"}}
        for category, reasons in required.items():
            require(any(entry.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategory" + category
                        and reasons.issubset(entry.get("NSPrivacyAccessedAPITypeReasons", []))
                        for entry in privacy.get("NSPrivacyAccessedAPITypes", [])),
                    "Missing privacy declaration for " + category)
    print("Validated unsigned", info.get("CFBundleDisplayName", info["CFBundleExecutable"]),
          "for iPhone arm64", info["CFBundleShortVersionString"], "build", info["CFBundleVersion"],
          "minimum iOS", info["MinimumOSVersion"], "SHA-256", hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 Scripts/verify-ipa.py AppCam-unsigned.ipa")
    verify(Path(sys.argv[1]))
