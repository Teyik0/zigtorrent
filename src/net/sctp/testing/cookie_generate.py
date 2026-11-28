import hashlib
import hmac
import json
import struct
import sys
from pathlib import Path

prefix = struct.pack(
    "!4sQI6I4H", b"ZTS1", 100, 30000, 1, 2, 0xFFFFFFFF, 0, 4096, 5242880, 16, 8, 5000, 5001
) + bytes([6]) * 32
encoded = prefix + hmac.digest(bytes([5]) * 32, b"zigtorrent-sctp-cookie-v1" + prefix, "sha256")
assert len(encoded) == 112
target = Path(__file__).parent / "cookie-python.bin"
if "--check" in sys.argv:
    assert target.read_bytes() == encoded
else:
    target.write_bytes(encoded)
print(json.dumps({"bytes": len(encoded), "sha256": hashlib.sha256(encoded).hexdigest()}))
