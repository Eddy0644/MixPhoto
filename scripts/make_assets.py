"""Deterministic artwork and simulator fixtures; no third-party dependencies."""
import struct
import zlib
from pathlib import Path


def png(path, width, height, pixel):
    def chunk(kind, payload):
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)
    data = b"".join(b"\0" + bytes(channel for x in range(width) for channel in pixel(x, y)) for y in range(height))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(data)) + chunk(b"IEND", b""))


def icon(x, y):
    if 160 <= x < 490 and 160 <= y < 864:
        return (98, 220, 189)
    if 530 <= x < 864 and 160 <= y < 490:
        return (255, 198, 103)
    if 530 <= x < 864 and 530 <= y < 864:
        return (173, 157, 251)
    return (23, 30, 49)


if __name__ == "__main__":
    png(Path("MixPhoto/Assets.xcassets/AppIcon.appiconset/Icon.png"), 1024, 1024, icon)
    png(Path("build/fixtures/First.png"), 800, 600, lambda x, y: (230, 50, 50) if x < 400 else (240, 190, 30))
    png(Path("build/fixtures/Second.png"), 600, 800, lambda x, y: (30, 100, 230) if y < 400 else (30, 190, 120))
