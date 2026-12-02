"""Reject simulator, signed, malformed, or incorrectly identified MixPhoto packages."""
import hashlib
import plistlib
import struct
import sys
import zipfile
from pathlib import Path


def verify(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        assert len(names) == len(set(names)), "Duplicate ZIP members"
        assert all(not name.startswith("/") and ".." not in name.split("/") for name in names), "Unsafe ZIP path"
        root = "Payload/MixPhoto.app/"
        assert all(name.startswith(root) or name == "Payload/" for name in names), "Unexpected payload"
        assert not any("_CodeSignature" in name or name.endswith("embedded.mobileprovision") for name in names), "Signed payload"
        info = plistlib.loads(archive.read(root + "Info.plist"))
        assert info["CFBundleIdentifier"] == "moe.eddy.mixphoto", "Wrong bundle identifier"
        assert info["MinimumOSVersion"] == "15.0", "Wrong minimum OS"
        assert info["CFBundleShortVersionString"] == "1.2" and info["CFBundleVersion"] == "3", "Wrong app version"
        assert info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "Not device platform"
        executable = archive.read(root + info["CFBundleExecutable"])
        magic = struct.unpack_from("<I", executable)[0]
        if magic == 0xBEBAFECA:
            count = struct.unpack_from(">I", executable, 4)[0]
            slices = [struct.unpack_from(">IIIII", executable, 8 + 20 * i) for i in range(count)]
            arm = [entry for entry in slices if entry[0] == 0x0100000C]
            assert len(arm) == 1, "Missing or duplicate arm64 slice"
            _, _, offset, size, _ = arm[0]
            executable = executable[offset:offset + size]
        magic, cpu, _, _, commands, command_bytes, _, _ = struct.unpack_from("<8I", executable)
        assert magic == 0xFEEDFACF and cpu == 0x0100000C, "Expected arm64 Mach-O"
        offset = 32
        platforms = []
        minimum_versions = []
        for _ in range(commands):
            cmd, size = struct.unpack_from("<II", executable, offset)
            assert size >= 8 and offset + size <= 32 + command_bytes, "Malformed load command"
            assert cmd != 0x1D, "LC_CODE_SIGNATURE present"
            if cmd == 0x32:
                platforms.append(struct.unpack_from("<I", executable, offset + 8)[0])
                minimum_versions.append(struct.unpack_from("<I", executable, offset + 12)[0])
            offset += size
        assert platforms == [2], f"Expected iOS device platform 2, got {platforms}"
        assert minimum_versions == [15 << 16], f"Mach-O was not linked for iOS 15.0: {minimum_versions}"
    digest = hashlib.file_digest(open(path, "rb"), "sha256").hexdigest()
    print(f"Verified unsigned arm64 MixPhoto 1.2, plist and Mach-O minimum iOS 15.0: {digest}  {Path(path).name}")


if __name__ == "__main__":
    verify(sys.argv[1])
