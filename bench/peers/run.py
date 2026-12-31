#!/usr/bin/env python3
import argparse
import collections
import hashlib
import json
import os
import re
import shutil
import statistics
import struct
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
BLOCK_BYTES = 16384
DATA_MIB = int(os.environ.get("DATA_MIB", "384"))
BLOOD_VERSION = "0.0.19"
BLOOD_INSTALLER = "https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh"
BTORRENT_URL = "https://github.com/nexxeln/btorrent"
BTORRENT_COMMIT = "d442a5c"
SEED_PORT = 7800
RELAY_PORT = 7900
CASES = [
    "tcp:v1:1:1024:0", "tcp:v1:4:1024:0", "tcp:v2:1:1024:0", "tcp:v2:4:1024:0",
    "tcp:v2:1:4096:0", "tcp:v2:4:4096:0", "tcp:v1:1:1024:50", "tcp:v1:4:1024:50",
    "tcp:v2:1:1024:50", "tcp:v2:4:1024:50", "utp:v1:1:1024:0", "utp:v1:1:1024:10",
    "utp:v1:1:1024:50", "utp:v1:4:1024:0", "utp:v1:4:1024:10", "utp:v1:4:1024:50",
]
Case = collections.namedtuple("Case", "transport version peers piece_kib round_trip_ms")


def run(command, **options):
    print("+", " ".join(map(str, command)), file=sys.stderr, flush=True)
    subprocess.run(list(map(str, command)), check=True, **options)


def build_zigtorrent(work, name, checkout):
    run([
        "zig", "build-exe", "-OReleaseSafe", "-lc", *([] if name == "native" else ["-mcpu", "baseline"]), "--dep", "zigtorrent",
        f"-Mroot={HERE / 'zigtorrent_client.zig'}",
        f"-Mzigtorrent={Path(checkout).resolve() / 'src/root.zig'}",
        f"-femit-bin={work / 'bin' / ('zigtorrent-' + name)}",
        "--cache-dir", work / "zig-cache",
    ])


def build_native(work):
    flags = subprocess.run(
        ["pkg-config", "--cflags", "--libs", "libtorrent-rasterbar"],
        check=True, capture_output=True, text=True,
    ).stdout.split()
    boost = ["-I/opt/homebrew/include"] if sys.platform == "darwin" else []
    for name in ("libtorrent_client", "libtorrent_seeder"):
        run(["c++", "-std=c++17", "-O2", HERE / f"{name}.cc", "-o", work / "bin" / name,
             *boost, *flags])
    run(["c++", "-std=c++17", "-O2", HERE / "utp_relay.cc", "-o", work / "bin/utp_relay"])
    run(["cc", "-O2", HERE / "wire_seeder.c", "-o", work / "bin/wire_seeder", "-lpthread"])


def build_btorrent(work):
    home = work / "blood-home"
    source = work / "btorrent"
    home.mkdir(exist_ok=True)
    installer = work / "install-blood.sh"
    run(["curl", "-fsSL", "-o", installer, BLOOD_INSTALLER])
    environment = {**os.environ, "HOME": str(home)}
    run(["sh", installer, "--version", BLOOD_VERSION, "--root", home / ".blood"], env=environment)
    environment["PATH"] = f"{home / '.blood/bin'}:{environment['PATH']}"
    if not source.exists():
        run(["git", "clone", BTORRENT_URL, source])
    run(["git", "checkout", "-f", BTORRENT_COMMIT], cwd=source)
    run(["blood", "pkg", "fetch"], cwd=source, env=environment)
    fetch = source / "harness/fetch.blood"
    tcp_settings = "enable_outgoing_utp: false, enable_incoming_utp: false"
    utp_settings = (
        "enable_outgoing_utp: true, enable_incoming_utp: true\n"
        "        enable_outgoing_tcp: false, enable_incoming_tcp: false"
    )
    original = fetch.read_text()
    if original.count(tcp_settings) != 1:
        raise SystemExit("the btorrent harness no longer has the expected transport settings")
    for name, text in (
        ("btorrent-tcp", original),
        ("btorrent-utp", original.replace(tcp_settings, utp_settings)),
    ):
        fetch.write_text(text)
        run(["blood", "build", "btorrent.harness.main", "-o", work / "bin" / name, "--release"],
            cwd=source, env=environment)
    fetch.write_text(original)


def data_folder(work, piece_kib):
    folder = work / f"data-{DATA_MIB}-{piece_kib}"
    if (folder / "ready").exists():
        return folder
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir()
    with open(folder / "data", "wb") as data, open(folder / "data.wire", "wb") as wire:
        for block in range(DATA_MIB * 64):
            payload = hashlib.shake_128(struct.pack(">I", block)).digest(BLOCK_BYTES)
            piece, begin = divmod(block * BLOCK_BYTES, piece_kib * 1024)
            data.write(payload)
            wire.write(struct.pack(">IBII", 9 + BLOCK_BYTES, 7, piece, begin) + payload)
    for version in ("v1", "v2"):
        run([work / "bin/libtorrent_seeder", "make", folder, folder / f"{version}.torrent",
             version, piece_kib])
    (folder / "ready").touch()
    return folder


def start(command):
    process = subprocess.Popen(
        list(map(str, command)), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if process.stdout.readline().strip() != "ready":
        process.kill()
        raise SystemExit(f"{command[0]} did not start")
    return process


def start_seeders(work, case, folder):
    processes = []
    ports = []
    torrent = folder / f"{case.version}.torrent"
    direct = case.transport == "tcp" and case.round_trip_ms == 0
    for index in range(case.peers):
        port = SEED_PORT + index
        ports.append(port)
        if direct:
            processes.append(start([
                work / "bin/wire_seeder", folder / "data.wire", port, case.piece_kib]))
            continue
        processes.append(start([
            work / "bin/libtorrent_seeder", "seed", torrent, folder, port, case.transport]))
        if case.transport == "tcp":
            relay = ["bun", HERE / "tcp_relay.ts"]
        else:
            relay = [work / "bin/utp_relay"]
        ports[-1] = RELAY_PORT + index
        processes.append(start([*relay, ports[-1], port, case.round_trip_ms, 0]))
    return processes, ports


def client_command(work, name, case, torrent, output, ports):
    addresses = [f"127.0.0.1:{port}" for port in ports]
    if name == "btorrent":
        return [work / f"bin/btorrent-{case.transport}", "fetch", torrent, output,
                "127.0.0.1:0", 0, 0, 0, 0, *addresses]
    if name == "libtorrent":
        return [work / "bin/libtorrent_client", torrent, output, *ports]
    binary, _, mode = name.partition("+")
    transport = f"{case.transport}-{mode}" if mode else case.transport
    return [work / f"bin/zigtorrent-{binary}", transport, torrent, output / "data", *ports]


def peak_mib(log):
    footprint = re.search(r"(\d+)\s+peak memory footprint", log)
    if footprint:
        return int(footprint[1]) / 1048576
    resident = re.search(r"Maximum resident set size \(kbytes\): (\d+)", log)
    return int(resident[1]) / 1024


def cpu_seconds(log):
    times = re.search(r"real\s+([\d.]+) user\s+([\d.]+) sys", log)
    if times:
        return float(times[1]) + float(times[2])
    return sum(float(re.search(rf"{name} time \(seconds\): ([\d.]+)", log)[1])
               for name in ("User", "System"))


def measure(command, transport, output, expected):
    shutil.rmtree(output, ignore_errors=True)
    output.mkdir(parents=True)
    timer = ["/usr/bin/time", "-l" if sys.platform == "darwin" else "-v"]
    environment = {**os.environ, "UTP": "1"} if transport == "utp" else os.environ
    try:
        result = subprocess.run([*timer, *map(str, command)], capture_output=True, text=True,
                                timeout=180, env=environment)
    except subprocess.TimeoutExpired as error:
        print("FAILED timeout", *map(str, command[:2]), (error.stderr or b"")[-600:], flush=True)
        return None
    lines = [line for line in result.stdout.splitlines() if '"seconds"' in line]
    for line in result.stderr.splitlines():
        if "SHARED" in line or "syscalls:" in line or "context-sw" in line:
            print(" ".join(map(str, command[:2])), line[:700], file=sys.stderr, flush=True)
    files = [path for path in output.rglob("*") if path.is_file()]
    if result.returncode != 0 or not lines or len(files) != 1:
        kept = [line for line in result.stderr.splitlines() if ": " not in line or "rror" in line
                or "failed" in line or "panic" in line or "Elapsed" in line or "signal" in line]
        print("FAILED", *map(str, command[:2]), result.returncode, len(files),
              " / ".join(kept)[:1500], flush=True)
        return None
    if subprocess.run(["cmp", "-s", files[0], expected]).returncode != 0:
        print("FAILED different bytes", *map(str, command[:2]), flush=True)
        return None
    seconds = json.loads(lines[-1])["seconds"]
    return seconds, cpu_seconds(result.stderr), peak_mib(result.stderr)


def wait_calm(limit):
    deadline = time.monotonic() + 600
    while os.getloadavg()[0] > limit and time.monotonic() < deadline:
        time.sleep(10)


def run_case(work, options, case):
    folder = data_folder(work, case.piece_kib)
    torrent = folder / f"{case.version}.torrent"
    output = Path(options.output or work / "output") / "peers-bench"
    wait_calm(options.load_max)
    rows = collections.defaultdict(list)
    failed = collections.Counter()
    seeders, ports = start_seeders(work, case, folder)
    try:
        for index in range(options.rounds):
            first = index % len(options.clients)
            for name in options.clients[first:] + options.clients[:first]:
                command = client_command(work, name, case, torrent, output, ports)
                row = measure(command, case.transport, output, folder / "data")
                if row is None:
                    failed[name] += 1
                else:
                    rows[name].append(row)
    finally:
        for process in seeders:
            process.kill()
            process.wait()
        shutil.rmtree(output, ignore_errors=True)
    for name in options.clients:
        report(case, name, rows[name], failed[name])


def report(case, name, rows, failed):
    result = {**case._asdict(), "client": name, "rounds": len(rows), "failed": failed}
    if rows:
        seconds, cpu, peak = zip(*rows)
        result["seconds"] = round(statistics.median(seconds), 4)
        result["seconds_min"] = round(min(seconds), 4)
        result["cpu_seconds"] = round(statistics.median(cpu), 3)
        result["cpu_per_gib"] = round(statistics.median(cpu) * 1024 / DATA_MIB, 2)
        result["peak_mib"] = round(statistics.median(peak), 1)
    print(json.dumps(result), flush=True)


def parse_case(text):
    transport, version, peers, piece_kib, round_trip_ms = text.split(":")
    if transport not in ("tcp", "utp") or version not in ("v1", "v2"):
        raise argparse.ArgumentTypeError(f"invalid case: {text}")
    return Case(transport, version, int(peers), int(piece_kib), int(round_trip_ms))


def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument("--work", type=Path, required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("build")
    build.add_argument("--zigtorrent", action="append", default=[], metavar="NAME=CHECKOUT")
    build.add_argument("--only-zigtorrent", action="store_true")
    bench = commands.add_parser("run")
    bench.add_argument("--case", action="append", type=parse_case, dest="cases")
    bench.add_argument("--rounds", type=int, default=15)
    bench.add_argument("--output")
    bench.add_argument("--load-max", type=float, default=4)
    bench.add_argument("clients", nargs="+")
    return parser.parse_args()


def main():
    options = parse_arguments()
    work = options.work.resolve()
    (work / "bin").mkdir(parents=True, exist_ok=True)
    if options.command == "build":
        for text in options.zigtorrent or [f"current={ROOT}"]:
            build_zigtorrent(work, *text.split("=", 1))
        if not options.only_zigtorrent:
            build_native(work)
            build_btorrent(work)
        return
    for case in options.cases or map(parse_case, CASES):
        run_case(work, options, case)


if __name__ == "__main__":
    main()
