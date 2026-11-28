import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import traceback


ROOT = Path(__file__).resolve().parent.parent
COMMAND = ["zig", "test", "src/proxy_test.zig"]
DIRECTIVES = re.compile(r'@(import|embedFile)\(\s*"([^"\n]+)"\s*\)')
COMPILERS = {"zig", "clang", "clang++", "gcc", "g++", "cc", "cc1", "ld", "ld.lld", "lld"}


def fingerprint(path):
    before = path.stat()
    hasher = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            hasher.update(block)
    after = path.stat()
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise RuntimeError("Input changed while hashing: " + str(path))
    return {"sha256": hasher.hexdigest(), "size": after.st_size}


def source_closure():
    pending = [ROOT / "src/proxy_test.zig", Path(__file__).resolve()]
    files = {}
    edges = []
    while pending:
        path = pending.pop().resolve(strict=True)
        name = str(path.relative_to(ROOT))
        if name in files:
            continue
        files[name] = fingerprint(path)
        if path.suffix != ".zig":
            continue
        for kind, target in DIRECTIVES.findall(path.read_text(encoding="utf-8")):
            edge = {"from": name, "kind": kind, "target": target}
            if kind == "import" and target in ("std", "builtin"):
                edge["resolution"] = "toolchain" if target == "std" else "compiler-generated"
            else:
                resolved = (path.parent / target).resolve(strict=True)
                if not resolved.is_file():
                    raise RuntimeError("Input is not a file: " + str(resolved))
                edge["resolved"] = str(resolved.relative_to(ROOT))
                pending.append(resolved)
            edges.append(edge)
    return {"files": dict(sorted(files.items())), "edges": edges}


def snapshot(zig, library):
    toolchain = {str(zig): fingerprint(zig)}
    for path in sorted(library.rglob("*")):
        if path.is_file():
            toolchain[str(path)] = fingerprint(path)
    if len(toolchain) < 2:
        raise RuntimeError("Empty toolchain library manifest")
    return {"closure": source_closure(), "toolchain": toolchain}


def save(directory, name, value):
    (directory / name).write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def admission(directory):
    listing = subprocess.check_output(["ps", "-axo", "pid=,ppid=,stat=,command="], text=True)
    (directory / "processes-before.txt").write_text(listing, encoding="utf-8")
    conflicts = []
    for line in listing.splitlines():
        fields = line.strip().split(None, 3)
        if len(fields) != 4:
            continue
        executable = fields[3].split()[0]
        name = Path(executable).name
        if name in COMPILERS or (".zig-cache/" in executable and name == "test"):
            conflicts.append(line)
    free = shutil.disk_usage(ROOT).free
    result = {"free_bytes": free, "required_bytes": 4 * 1024**3,
              "conflicts": conflicts, "time": time.time()}
    save(directory, "admission.json", result)
    if free < result["required_bytes"] or conflicts:
        raise RuntimeError("Admission refused: reserve or concurrent compiler/test")
    return result


def run_once(directory, zig, library):
    result = {"argv": COMMAND, "cwd": str(ROOT), "pid": None, "returncode": None,
              "signal": None, "signals_sent": [], "test_started": False,
              "started": None, "ended": None, "sources_unchanged": None,
              "toolchain_unchanged": None, "lane_returned": False}
    before = None
    process = None
    try:
        before = snapshot(zig, library)
        save(directory, "before.json", before)
        admission(directory)
        with (directory / "stdout.log").open("wb") as stdout:
            with (directory / "stderr.log").open("wb") as stderr:
                result["started"] = time.time()
                process = subprocess.Popen(COMMAND, cwd=ROOT, stdout=stdout, stderr=stderr)
                result.update(pid=process.pid, test_started=True)
                save(directory, "running.json", result)
                print("PID", process.pid, flush=True)
                code = process.wait()
                result.update(returncode=code, signal=-code if code < 0 else None,
                              termination="natural", ended=time.time())
    except Exception:
        result["collector_error"] = traceback.format_exc()
        (directory / "collector-stderr.log").write_text(result["collector_error"])
    finally:
        result["free_bytes_after"] = shutil.disk_usage(ROOT).free
        terminal = process is None or process.poll() is not None
        if before is not None and terminal:
            try:
                after = snapshot(zig, library)
                save(directory, "after.json", after)
                result["sources_unchanged"] = before["closure"] == after["closure"]
                result["toolchain_unchanged"] = before["toolchain"] == after["toolchain"]
            except Exception:
                result["post_collector_error"] = traceback.format_exc()
        result["lane_returned"] = terminal
        result["finished"] = time.time()
        save(directory, "result.json", result)
        print(json.dumps(result), flush=True)
    return 0 if (result["returncode"] == 0 and result["sources_unchanged"] is True
                 and result["toolchain_unchanged"] is True
                 and "collector_error" not in result) else 1


def main():
    parser = argparse.ArgumentParser(description="Single proxy gate; requires an explicit Core slot")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--zig-lib", type=Path)
    args = parser.parse_args()
    zig_name = shutil.which("zig")
    if zig_name is None:
        raise RuntimeError("zig not found")
    zig = Path(zig_name).resolve(strict=True)
    library = (args.zig_lib or zig.parent.parent / "lib/zig").resolve(strict=True)
    args.output.mkdir(parents=True, exist_ok=False)
    save(args.output, "wrapper.json", {"wrapper": fingerprint(Path(__file__)),
         "zig": str(zig), "library": str(library), "argv": COMMAND,
         "source_parser": "literal import/embedFile directives in .zig files only",
         "invocations_max": 1, "automatic_retry": False})
    return run_once(args.output, zig, library)


if __name__ == "__main__":
    sys.exit(main())
