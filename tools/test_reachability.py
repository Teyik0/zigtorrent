import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IMPORT = re.compile(r'@import\(\s*"([^"\n]+\.zig)"\s*\)')
TEST = re.compile(r'^test\b', re.MULTILINE)
DEFAULT_ROOTS = ["src/root.zig", "src/main.zig", "src/rtc_transfer_test.zig"]


def closure(roots):
    seen = set()
    pending = [ROOT / root for root in roots]
    while pending:
        path = pending.pop().resolve()
        if path in seen or not path.is_file():
            continue
        seen.add(path)
        for target in IMPORT.findall(path.read_text(encoding="utf-8", errors="replace")):
            pending.append(path.parent / target)
    return seen


def main():
    parser = argparse.ArgumentParser(
        description="List src/*.zig files with test blocks that no test root imports")
    parser.add_argument("--root", action="append", default=[])
    parser.add_argument("--all", action="store_true", help="also list files without tests")
    arguments = parser.parse_args()
    reached = closure(DEFAULT_ROOTS + arguments.root)
    unreached = []
    for path in sorted((ROOT / "src").rglob("*.zig")):
        if path.resolve() in reached:
            continue
        tests = len(TEST.findall(path.read_text(encoding="utf-8", errors="replace")))
        if tests or arguments.all:
            unreached.append((path.relative_to(ROOT), tests))
    for path, tests in unreached:
        print(str(path) + " tests=" + str(tests))
    return 1 if any(tests for _, tests in unreached) else 0


if __name__ == "__main__":
    sys.exit(main())
