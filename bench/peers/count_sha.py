import re
import sys

found = total = 0
for text in open(sys.argv[1], errors="replace"):
    raw = re.match(r"^OBJD-T: ([0-9a-f]+)", text)
    data = bytes.fromhex(raw[1]) if raw else b""
    for at in range(0, len(data) - 3, 4):
        word = int.from_bytes(data[at:at + 4], "little")
        total += 1
        found += (word & 0xffe08c00) == 0x5e000000 or (word & 0xfffe0c00) == 0x5e280800
print(f"{found} of {total}")
