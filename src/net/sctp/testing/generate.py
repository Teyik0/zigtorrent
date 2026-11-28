import hashlib
import json
import struct
import sys
from pathlib import Path


def crc32c(data):
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82F63B78 if crc & 1 else 0)
    return crc ^ 0xFFFFFFFF


def padded(data):
    return data + bytes((-len(data)) % 4)


def parameter(kind, value):
    return padded(struct.pack("!HH", kind, len(value) + 4) + value)


def chunk(kind, value, flags=0):
    return padded(struct.pack("!BBH", kind, flags, len(value) + 4) + value)


def packet(tag, *chunks):
    data = struct.pack("!HHII", 5000, 5000, tag, 0) + b"".join(chunks)
    return data[:8] + struct.pack("<I", crc32c(data)) + data[12:]


def data(tsn, sequence, ppid, payload):
    return chunk(0, struct.pack("!IHHI", tsn, 1, sequence, ppid) + payload, 3)


assert crc32c(b"123456789") == 0xE3069283
initial = struct.pack("!IIHHI", 0x11223344, 65536, 16, 32, 0xFFFFFFFE)
initial += parameter(0x8008, b"\x82") + parameter(0xC000, b"")
cookie = b"signed-test-cookie"
acknowledgement = struct.pack("!IIHHI", 0xAABBCCDD, 32768, 32, 16, 7)
acknowledgement += parameter(7, cookie)
opened = struct.pack("!BBHIHH", 3, 0, 256, 0, 10, 0) + b"webtorrent"
sack = struct.pack("!IIHHHHHHII", 0xFFFFFFFF, 12345, 2, 2, 2, 4, 9, 9, 0xFFFFFFFF, 7)
fixtures = {
    "init.bin": packet(0, chunk(1, initial)),
    "init-ack.bin": packet(0x11223344, chunk(2, acknowledgement)),
    "data-open.bin": packet(0xAABBCCDD, data(0xFFFFFFFE, 0, 50, opened)),
    "data-binary.bin": packet(0xAABBCCDD, data(0xFFFFFFFF, 1, 53, bytes(range(255)))),
    "data-empty.bin": packet(0xAABBCCDD, data(0, 2, 57, b"\0")),
    "sack.bin": packet(0x11223344, chunk(3, sack)),
    "cookie-data.bin": packet(0xAABBCCDD, chunk(10, cookie), data(7, 0, 53, b"torrent")),
    "heartbeat.bin": packet(0xAABBCCDD, chunk(4, parameter(1, bytes(range(8))))),
    "dcep-open.bin": opened,
}
manifest = []
root = Path(__file__).parent
for name, value in fixtures.items():
    target = root / name
    if "--check" in sys.argv:
        assert target.read_bytes() == value, name
    else:
        target.write_bytes(value)
    manifest.append({"path": name, "bytes": len(value), "sha256": hashlib.sha256(value).hexdigest()})
encoded = (json.dumps(manifest, indent=2) + "\n").encode()
if "--check" in sys.argv:
    assert (root / "manifest.json").read_bytes() == encoded
else:
    (root / "manifest.json").write_bytes(encoded)
print(json.dumps({"fixtures": len(fixtures), "check": "--check" in sys.argv, "crc32c": "bitwise"}))
