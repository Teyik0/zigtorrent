import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def inspect_report(log, exit_code, iterations_min):
    runs = re.findall(r"Runs: (\d+) -> (\d+)", log)
    failures = [line for line in log.splitlines() if any(marker in line for marker in (
        "run test failure", "failed with error.", "input saved to", "error: test '",
    ))]
    start, end = (map(int, runs[-1]) if runs else (0, 0))
    complete = len(runs) == 1 and end - start >= iterations_min
    return {
        "passed": exit_code == 0 and complete and not failures,
        "exit_code": exit_code,
        "iterations_min": iterations_min,
        "runs_start": start,
        "runs_end": end,
        "executions_reported": end - start,
        "complete_report": complete,
        "failure_lines": failures,
    }


def iteration_limit(value):
    match = re.fullmatch(r"([1-9][0-9]*)([KMG]?)", value)
    if not match:
        raise argparse.ArgumentTypeError("Expected a positive iteration limit, such as 10K")
    return int(match[1]) * {"": 1, "K": 1000, "M": 1000000, "G": 1000000000}[match[2]]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("target", choices=[
        "packet", "congestion", "path-mtu", "connection", "flow-control", "batching", "duplex",
        "multiplexer", "sha1", "sha256",
        "storage-padding",
    ])
    parser.add_argument("--iterations", default="10K", type=iteration_limit)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--check-log", type=Path)
    args = parser.parse_args()
    if args.check_log:
        report = inspect_report(args.check_log.read_text(), 0, args.iterations)
    else:
        if not args.output:
            parser.error("--output is required when running Zig")
        args.output.mkdir(parents=True, exist_ok=False)
        root = Path(__file__).resolve().parents[2]
        sources = [Path(__file__).resolve(), root / "build.zig",
                   root / "src/crypto/sha1.zig", root / "src/crypto/sha256_pair.zig",
                   *sorted((root / "src/net/utp").glob("*.zig")),
                   *sorted((root / "src/storage").glob("*.zig"))]
        hashes = {str(path.relative_to(root)): hashlib.sha256(path.read_bytes()).hexdigest()
                  for path in sources}
        prefix = "fuzz-" if args.target in ("sha1", "sha256", "storage-padding") else "fuzz-utp-"
        target = prefix + args.target
        command = ["zig", "build", target,
                   "--fuzz=" + str(args.iterations), "-j1", "--summary", "all"]
        child = subprocess.Popen(command, cwd=root, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, text=True,
                                 env={**os.environ, "NO_COLOR": "1"})
        with (args.output / "run.log").open("w") as output:
            for line in child.stdout:
                output.write(line)
                print(line, end="", flush=True)
        report = inspect_report((args.output / "run.log").read_text(),
                                child.wait(), args.iterations)
        report["command"] = command
        report["zig_version"] = subprocess.check_output(["zig", "version"], text=True).strip()
        report["source_sha256"] = hashes
        report["inputs_unchanged"] = all(
            hashlib.sha256(path.read_bytes()).hexdigest() == hashes[str(path.relative_to(root))]
            for path in sources)
        report["passed"] = report["passed"] and report["inputs_unchanged"]
        (args.output / "result.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
