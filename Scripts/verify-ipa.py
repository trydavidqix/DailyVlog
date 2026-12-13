"""Check the unsigned AppCam device package on the runner and after download."""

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
        require(archive.getinfo(root + "AppCam").external_attr >> 16 & 0o111, "Missing execute bit")
        verify_binary(archive.read(root + "AppCam"))
        require(archive.getinfo(root + "Assets.car").file_size > 0, "Empty assets")
        require(archive.read(root + "ThirdPartyNotices.txt") == (resources / "ThirdPartyNotices.txt").read_bytes(),
                "Missing or changed license text")
        privacy = plistlib.loads(archive.read(root + "PrivacyInfo.xcprivacy"))
        require(privacy == plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes()),
                "Privacy manifest changed")
    print("Validated unsigned AppCam for iPhone arm64", info["CFBundleShortVersionString"],
          "minimum iOS", info["MinimumOSVersion"], "SHA-256", hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python3 Scripts/verify-ipa.py AppCam-unsigned.ipa")
    verify(Path(sys.argv[1]))
