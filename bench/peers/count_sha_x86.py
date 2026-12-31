import re
import sys

found = blocks = 0
raw = ""
operations = re.compile(rb"\x0f\x38[\xc8-\xcd]|\x0f\x3a\xcc")


def close():
    global raw, found
    found += len(operations.findall(bytes.fromhex(raw)))
    raw = ""


for text in open(sys.argv[1], errors="replace"):
    match = re.match(r"^OBJD-T: ([0-9a-f]+)", text)
    if match:
        raw += match[1]
        continue
    close()
    blocks += text.startswith("IN:")
    found += bool(re.search(r"\bsha(1|256)(rnds|msg|nexte)", text))
close()
print(f"{found} in {blocks} blocks")
