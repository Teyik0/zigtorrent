import argparse
import hashlib
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
from pathlib import Path

LIBTORRENT_VERSION = "2.1.2"
PROCESS_TIMEOUT_S = 90
COMPILE_TIMEOUT_S = 600
PAYLOAD_BYTES = 40000
PIECE_BYTES = 65536

IP_FILTER_DECISIONS = 16


class Skip(Exception):
    pass


def log(message):
    print("[libtorrent-interop] " + message, file=sys.stderr, flush=True)


def pkg_config(*arguments):
    tool = shutil.which("pkg-config")
    if tool is None:
        raise Skip("pkg-config is not installed")
    result = subprocess.run([tool, *arguments, "libtorrent-rasterbar"],
                            capture_output=True, text=True)
    if result.returncode != 0:
        raise Skip("pkg-config cannot find libtorrent-rasterbar: " + result.stderr.strip())
    return result.stdout.split()


def compile_reference(source, output):
    version = " ".join(pkg_config("--modversion"))
    if version != LIBTORRENT_VERSION:
        raise Skip("libtorrent-rasterbar " + version + " found, " + LIBTORRENT_VERSION
                   + " required")
    compiler = shutil.which("clang++")
    if compiler is None:
        raise Skip("clang++ is not installed")
    command = [compiler, "-std=c++17", "-O1"]
    if Path("/opt/homebrew/include").is_dir():
        command.append("-I/opt/homebrew/include")
    command += pkg_config("--cflags") + [str(source), "-o", str(output)]
    command += pkg_config("--libs")
    log("compile: " + " ".join(command))
    result = subprocess.run(command, capture_output=True, text=True,
                            timeout=COMPILE_TIMEOUT_S)
    if result.returncode != 0:
        sys.stderr.write(result.stderr)
        raise RuntimeError("reference compilation failed: " + str(source))
    return {"version": version, "compiler": compiler, "source": str(source),
            "source_sha256": sha256_file(source)}


def sha256_file(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def bencode(value):
    if isinstance(value, int):
        return b"i" + str(value).encode() + b"e"
    if isinstance(value, bytes):
        return str(len(value)).encode() + b":" + value
    if isinstance(value, str):
        return bencode(value.encode())
    if isinstance(value, dict):
        items = sorted((key.encode(), item) for key, item in value.items())
        return b"d" + b"".join(bencode(key) + bencode(item) for key, item in items) + b"e"
    raise TypeError("unsupported bencode value")


def free_port():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


class Process:
    def __init__(self, name, command, stdin=False):
        self.name = name
        self.command = [str(part) for part in command]
        self.handle = subprocess.Popen(self.command, stdout=subprocess.PIPE,
                                       stderr=subprocess.PIPE, text=True,
                                       stdin=subprocess.PIPE if stdin else None)
        self.lines = []
        self.errors = []
        self.first = threading.Event()
        self.readers = [threading.Thread(target=self.read_stdout),
                        threading.Thread(target=self.read_stderr)]
        for reader in self.readers:
            reader.start()

    def read_stdout(self):
        for line in self.handle.stdout:
            self.lines.append(line.rstrip("\n"))
            self.first.set()
        self.first.set()

    def read_stderr(self):
        for line in self.handle.stderr:
            self.errors.append(line.rstrip("\n"))

    def close_stdin(self):
        if self.handle.stdin is not None:
            self.handle.stdin.close()

    def first_event(self):
        if not self.first.wait(PROCESS_TIMEOUT_S) or not self.lines:
            raise RuntimeError(self.name + " produced no event")
        event = json.loads(self.lines[0])
        if "port" not in event and event.get("event") != "listening":
            self.handle.wait(PROCESS_TIMEOUT_S)
            raise RuntimeError(self.name + " failed before listening: "
                               + " | ".join(self.errors[-5:]))
        return event

    def finish(self):
        self.close_stdin()
        try:
            code = self.handle.wait(PROCESS_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            self.handle.kill()
            code = self.handle.wait()
        for reader in self.readers:
            reader.join()
        verdicts = [json.loads(line) for line in self.lines if '"verdict"' in line]
        verdicts += [json.loads(line) for line in self.errors
                     if line.startswith("{") and '"verdict"' in line]
        return {"name": self.name, "command": self.command, "exit_code": code,
                "verdict": verdicts[-1] if verdicts else None, "stdout": self.lines,
                "stderr_tail": self.errors[-20:]}


def passed(result):
    verdict = result["verdict"]
    return result["exit_code"] == 0 and verdict is not None and verdict["verdict"] == "passed"


def mse_fixture(work):
    payload = bytes((index * 31 + 7) % 251 for index in range(PAYLOAD_BYTES))
    info = {"length": len(payload), "name": "payload.bin", "piece length": PIECE_BYTES,
            "pieces": hashlib.sha1(payload).digest()}
    torrent = work / "fixture.torrent"
    torrent.write_bytes(bencode({"info": info}))
    expected = work / "expected.bin"
    expected.write_bytes(payload)
    seed_directory = work / "seed"
    seed_directory.mkdir()
    (seed_directory / "payload.bin").write_bytes(payload)
    infohash = hashlib.sha1(bencode(info)).hexdigest()
    return torrent, expected, seed_directory, infohash, hashlib.sha256(payload).hexdigest()


def mse_row(arguments, fixture, reference, case, index):
    zig_role, zig_direction, transport = case
    torrent, expected, seed_directory, infohash, digest = fixture
    work = Path(arguments.work)
    reference_role = "download" if zig_direction == "seed" else "seed"
    directory = seed_directory
    if reference_role == "download":
        directory = work / ("download-" + str(index))
        directory.mkdir()
    if zig_role == "dial":
        cpp = Process("libtorrent", [reference, reference_role, torrent, directory, 0, expected,
                                     transport])
        port = cpp.first_event()["port"]
        zig = Process("zig", [arguments.probe, "dial", "127.0.0.1:" + str(port), infohash,
                              expected, zig_direction, transport])
    else:
        zig = Process("zig", [arguments.probe, "accept", "127.0.0.1:0", infohash, expected,
                              zig_direction, transport])
        port = zig.first_event()["port"]
        cpp = Process("libtorrent", [reference, reference_role, torrent, directory, port,
                                     expected, transport])
    results = [zig.finish(), cpp.finish()]
    zig_verdict = results[0]["verdict"] or {}
    cpp_verdict = results[1]["verdict"] or {}
    ok = all(passed(result) for result in results)
    ok = ok and zig_verdict.get("sha256") == digest and zig_verdict.get("rc4") is True
    ok = ok and cpp_verdict.get("observed_rc4") is True
    ok = ok and cpp_verdict.get("bytes") == PAYLOAD_BYTES
    ok = ok and cpp_verdict.get("transport") == transport
    if ok and reference_role == "download":
        ok = sha256_file(directory / "payload.bin") == digest
    return {"zig": zig_role + "/" + zig_direction, "libtorrent": reference_role,
            "transport": transport,
            "verdict": "passed" if ok else "failed", "processes": results}


def run_mse(arguments, work):
    reference = work / "mse_libtorrent"
    identity = compile_reference(arguments.source, reference)
    fixture = mse_fixture(work)
    rows = []
    cases = [(role, direction, transport) for transport in ("tcp", "utp")
             for role, direction in (("dial", "seed"), ("dial", "download"),
                                     ("accept", "seed"), ("accept", "download"))]
    for index, case in enumerate(cases):
        row = mse_row(arguments, fixture, reference, case, index)
        log("mse " + row["transport"] + " zig " + row["zig"] + " vs libtorrent "
            + row["libtorrent"] + ": " + row["verdict"])
        rows.append(row)
    ok = all(row["verdict"] == "passed" for row in rows)
    return {"reference": identity, "infohash": fixture[3], "payload_sha256": fixture[4],
            "payload_bytes": PAYLOAD_BYTES, "rows": rows, "verdict": "passed" if ok else "failed"}


def run_ip_filter(arguments, work):
    reference = work / "ip_filter_libtorrent"
    identity = compile_reference(arguments.source, reference)
    outputs = {}
    for name, command in (("zig", [arguments.probe]), ("libtorrent", [str(reference)])):
        result = subprocess.run(command, capture_output=True, text=True,
                                timeout=PROCESS_TIMEOUT_S)
        if result.returncode != 0:
            sys.stderr.write(result.stderr)
            raise RuntimeError(name + " ip filter probe failed")
        outputs[name] = json.loads(result.stdout)
    decisions = 0
    differences = []
    pairs = zip(outputs["zig"]["cases"], outputs["libtorrent"]["cases"])
    for zig_case, cpp_case in pairs:
        if zig_case["name"] != cpp_case["name"] or zig_case["queries"] != cpp_case["queries"]:
            raise RuntimeError("ip filter cases are not aligned")
        for query, zig, cpp in zip(zig_case["queries"], zig_case["blocked"],
                                   cpp_case["blocked"]):
            decisions += 1
            if zig != cpp:
                differences.append({"case": zig_case["name"], "query": query,
                                    "zig": zig, "libtorrent": cpp})
    ok = not differences and decisions == IP_FILTER_DECISIONS
    return {"reference": identity, "libtorrent_runtime": outputs["libtorrent"].get("version"),
            "decisions": decisions, "agreements": decisions - len(differences),
            "differences": differences,
            "verdict": "passed" if ok else "failed"}


def run_holepunch(arguments, work):
    reference = work / "holepunch_libtorrent"
    identity = compile_reference(arguments.source, reference)
    initiator_port = free_port()
    target_port = free_port()
    while target_port == initiator_port:
        target_port = free_port()
    frames = subprocess.run([arguments.probe, str(initiator_port), str(target_port)],
                            capture_output=True, text=True, timeout=PROCESS_TIMEOUT_S)
    if frames.returncode != 0:
        sys.stderr.write(frames.stderr)
        raise RuntimeError("holepunch frame probe failed")
    frames_path = work / "frames.txt"
    frames_path.write_text(frames.stdout)
    harness = Process("libtorrent", [reference, initiator_port, target_port, frames_path,
                                     work / "relay"])
    result = harness.finish()
    events = [json.loads(line) for line in result["stdout"] if line.startswith("{")]
    utp = run_holepunch_utp_target(arguments, reference, work)
    fixture = holepunch_fixture(work)
    initiator_legs = {name: run_holepunch_initiator(arguments, reference, fixture, name)
                      for name in ("zig-target", "lt-target")}
    for name, leg in initiator_legs.items():
        log("holepunch libtorrent initiator via engine relay to " + name + ": "
            + leg["verdict"])
    ok = passed(result) and utp["verdict"] == "passed"
    ok = ok and all(leg["verdict"] == "passed" for leg in initiator_legs.values())
    return {"reference": identity, "initiator_port": initiator_port,
            "target_port": target_port, "zig_frames": frames.stdout.split(),
            "events": events, "process": result, "utp_target": utp,
            "libtorrent_initiator": initiator_legs,
            "verdict": "passed" if ok else "failed"}


HOLEPUNCH_PAYLOAD_BYTES = 4 * 1024 * 1024
HOLEPUNCH_PIECE_BYTES = 32768
HOLEPUNCH_SETTLE_S = 2


def holepunch_fixture(work):
    root = work / "swarm"
    content = root / "seed"
    content.mkdir(parents=True)
    payload = bytes((index * 13 + 5) % 251 for index in range(HOLEPUNCH_PAYLOAD_BYTES))
    (content / "payload.bin").write_bytes(payload)
    pieces = b"".join(hashlib.sha1(payload[offset:offset + HOLEPUNCH_PIECE_BYTES]).digest()
                      for offset in range(0, len(payload), HOLEPUNCH_PIECE_BYTES))
    info = {"length": len(payload), "name": "payload.bin",
            "piece length": HOLEPUNCH_PIECE_BYTES, "pieces": pieces}
    torrent = root / "swarm.torrent"
    torrent.write_bytes(bencode({"info": info}))
    return {"root": root, "torrent": torrent, "content": content / "payload.bin",
            "infohash": hashlib.sha1(bencode(info)).hexdigest()}


def holepunch_directory(fixture, name):
    directory = fixture["root"] / name
    directory.mkdir()
    return directory


def run_holepunch_initiator(arguments, reference, fixture, target_kind):
    relay = Process("zig-relay", [arguments.probe, "engine-relay", fixture["torrent"],
                                  fixture["content"]], stdin=True)
    relay_port = relay.first_event()["port"]
    if target_kind == "zig-target":
        target = Process("zig-target", [arguments.probe, "zig-target", relay_port,
                                        fixture["infohash"]])
    else:
        target = Process("libtorrent-target", [
            reference, "lt-target", fixture["torrent"],
            holepunch_directory(fixture, target_kind + "-target"), relay_port, 0])
    target_port = target.first_event()["port"]
    threading.Event().wait(HOLEPUNCH_SETTLE_S)
    initiator = Process("libtorrent-initiator", [
        reference, "lt-initiator", fixture["torrent"],
        holepunch_directory(fixture, target_kind + "-initiator"), relay_port, target_port])
    initiator_port = initiator.first_event()["port"]
    results = [initiator.finish(), target.finish()]
    relay.close_stdin()
    results.append(relay.finish())
    target_verdict = results[1]["verdict"] or {}
    initiator_verdict = [json.loads(line) for line in results[0]["stdout"]
                         if '"initiator_reached"' in line]
    reached = initiator_verdict[-1] if initiator_verdict else {}
    punched = [json.loads(line) for line in results[1]["stdout"]
               if '_holepunched"' in line]
    punched_event = punched[-1] if punched else {}
    punched_port = punched_event.get("initiator_port", punched_event.get("peer_port"))
    ok = all(passed(result) for result in results)
    ok = ok and reached.get("peer_port") == target_port and punched_port == initiator_port
    ok = ok and reached.get("rendezvous_sent") is True
    if target_kind == "lt-target":
        ok = ok and punched_event.get("holepunched") is True
    return {"target": target_kind, "relay_port": relay_port, "target_port": target_port,
            "initiator_port": initiator_port, "initiator": reached, "target_event":
            punched_event, "target_verdict": target_verdict, "processes": results,
            "verdict": "passed" if ok else "failed"}


def run_holepunch_utp_target(arguments, reference, work):
    probe = Process("zig", [arguments.probe, "utp-target"])
    listening = probe.first_event()
    harness = Process("libtorrent", [reference, "utp-target", listening["relay_port"],
                                     listening["initiator_port"], work / "utp_target"])
    target = harness.finish()
    relay = probe.finish()
    ok = passed(target) and passed(relay)
    return {"listening": listening, "libtorrent": target, "zig": relay,
            "verdict": "passed" if ok else "failed"}


RESUME_FIELDS = ("v1", "v2", "name", "has_info", "paused", "auto_managed", "upload_mode",
                 "share_mode", "super_seeding", "seed_mode", "sequential_download",
                 "file_priorities", "piece_priorities", "trackers", "url_seeds", "peers",
                 "have_pieces", "unfinished", "total_uploaded", "total_downloaded",
                 "active_time", "finished_time", "seeding_time", "last_download",
                 "last_upload", "upload_limit", "download_limit", "max_connections",
                 "max_uploads", "disable_dht", "disable_lsd", "disable_pex", "banned_peers",
                 "trees", "save_path")
ENGINE_EXPECTED = {"max_connections": 50, "max_uploads": 4, "disable_dht": True,
                   "disable_lsd": True, "disable_pex": True, "banned_peers": 1,
                   "upload_limit": 1000, "download_limit": 2000, "auto_managed": False,
                   "paused": False, "total_uploaded": 1024, "total_downloaded": 65536}


def run_json(command, label):
    result = subprocess.run([str(part) for part in command], capture_output=True, text=True,
                            timeout=PROCESS_TIMEOUT_S)
    if result.returncode != 0:
        sys.stderr.write(result.stderr)
        raise RuntimeError(label + " failed")
    return json.loads(result.stdout.strip().splitlines()[-1])


def compare_resume(expected, actual):
    return [{"field": field, "expected": expected.get(field), "actual": actual.get(field)}
            for field in RESUME_FIELDS if expected.get(field) != actual.get(field)]


def run_resume(arguments, work):
    reference = work / "resume_libtorrent"
    identity = compile_reference(arguments.source, reference)
    written = run_json([reference, "write", work], "libtorrent write_resume_data_buf")
    zig_loaded = run_json([arguments.probe, "load", work / "libtorrent.resume"],
                          "zig load of libtorrent resume")
    ours = work / "zig.resume"
    run_json([arguments.probe, "write", work / "hybrid.torrent", written["save_path"], ours],
             "zig resume encode")
    lt_loaded = run_json([reference, "read", ours], "libtorrent read_resume_data")
    zig_differences = compare_resume(written, zig_loaded)
    lt_differences = compare_resume(written, lt_loaded)
    engine_rows = [run_engine_resume(arguments, reference, work, name)
                   for name in ("hybrid", "v2")]
    ok = not zig_differences and not lt_differences and lt_loaded.get("info_valid") is True
    ok = ok and all(row["verdict"] == "passed" for row in engine_rows)
    return {"reference": identity, "libtorrent_written": written, "zig_loaded": zig_loaded,
            "libtorrent_loaded_zig": lt_loaded, "zig_differences": zig_differences,
            "libtorrent_differences": lt_differences, "engine": engine_rows,
            "verdict": "passed" if ok else "failed"}


def run_engine_resume(arguments, reference, work, name):
    output = work / ("engine-" + name + ".resume")
    zig_view = run_json([arguments.probe, "engine", work / (name + ".torrent"),
                         work / "payload", output], "zig engine " + name + " resume")
    lt_view = run_json([reference, "read", output], "libtorrent read engine " + name)
    checked = run_json([reference, "verify", output], "libtorrent verify engine " + name)
    differences = compare_resume(zig_view, lt_view)
    expected = dict(ENGINE_EXPECTED, save_path=str(work), have_pieces=lt_view.get("have_pieces"))
    mismatched = [{"field": field, "expected": value, "actual": lt_view.get(field)}
                  for field, value in expected.items() if lt_view.get(field) != value]
    if not lt_view.get("have_pieces"):
        mismatched.append({"field": "have_pieces", "expected": "all", "actual": 0})
    if not lt_view.get("trees"):
        mismatched.append({"field": "trees", "expected": "generated", "actual": 0})
    ok = (not differences and not mismatched and lt_view.get("info_valid") is True
          and checked.get("trees_valid") is True and checked.get("seeding") is True)
    log("engine resume " + name + ": " + ("passed" if ok else "failed"))
    return {"torrent": name, "zig_view": zig_view, "libtorrent_view": lt_view,
            "libtorrent_verify": checked, "differences": differences,
            "expected_mismatches": mismatched, "verdict": "passed" if ok else "failed"}


def bdecode(data, offset=0):
    lead = data[offset:offset + 1]
    if lead == b"i":
        end = data.index(b"e", offset)
        return int(data[offset + 1:end]), end + 1
    if lead in (b"d", b"l"):
        offset += 1
        items = []
        while data[offset:offset + 1] != b"e":
            value, offset = bdecode(data, offset)
            items.append(value)
        if lead == b"l":
            return items, offset + 1
        return {items[index].decode(): items[index + 1]
                for index in range(0, len(items), 2)}, offset + 1
    colon = data.index(b":", offset)
    length = int(data[offset:colon])
    return data[colon + 1:colon + 1 + length], colon + 1 + length


def settings_written(path):
    document, _ = bdecode(Path(path).read_bytes())
    return {key: value.decode() if isinstance(value, bytes) else value
            for key, value in document.get("settings", {}).items()}


def compare_settings(expected, actual, names):
    return [{"setting": name, "expected": expected.get(name), "actual": actual.get(name)}
            for name in sorted(names) if expected.get(name) != actual.get(name)]


def run_settings(arguments, work):
    reference = work / "settings_libtorrent"
    identity = compile_reference(arguments.source, reference)
    lt_state = work / "libtorrent.state"
    lt_effective = run_json([reference, "write", lt_state], "libtorrent write_session_params")
    lt_written = settings_written(lt_state)
    zig_roundtrip = run_json([arguments.probe, "roundtrip", lt_state, work / "zig.state"],
                             "zig load and save of libtorrent session params")
    lt_names = set(lt_effective)
    shared = sorted(set(zig_roundtrip) & lt_names)
    zig_only = sorted(set(zig_roundtrip) - lt_names)
    lt_reread = run_json([reference, "read", work / "zig.state"],
                         "libtorrent read_session_params of zig state")
    zig_custom = run_json([arguments.probe, "write", work / "zig_custom.state"],
                          "zig custom session params")
    lt_custom = run_json([reference, "read", work / "zig_custom.state"],
                         "libtorrent read_session_params of zig custom state")
    unknown_to_zig = sorted(set(lt_written) - set(zig_roundtrip))
    differences = {
        "libtorrent_to_zig": compare_settings(lt_written, zig_roundtrip, lt_written),
        "zig_to_libtorrent": compare_settings(zig_roundtrip, lt_reread, shared),
        "full_round_trip": compare_settings(lt_effective, lt_reread, lt_written),
        "zig_custom_to_libtorrent": compare_settings(
            zig_custom, lt_custom, set(zig_custom) & lt_names),
    }
    ok = not unknown_to_zig and all(not rows for rows in differences.values())
    return {"reference": identity, "libtorrent_written": lt_written,
            "libtorrent_names": len(lt_names), "zig_keys": len(zig_roundtrip),
            "shared_keys": len(shared), "zig_only_keys": zig_only,
            "written_keys_unknown_to_zig": unknown_to_zig, "differences": differences,
            "verdict": "passed" if ok else "failed"}


SSL_NAME = "payload.bin"
SSL_ROWS = (("v1", "dial", "p256-sec1"), ("v1", "accept", "rsa-pkcs1"),
            ("v2", "dial", "rsa-pkcs1"), ("v2", "accept", "p256-sec1"),
            ("hybrid", "dial", "rsa-pkcs8"), ("hybrid", "accept", "p256-pkcs8"))


def openssl(*arguments):
    tool = shutil.which("openssl")
    if tool is None:
        raise Skip("openssl is not installed")
    result = subprocess.run([tool, *[str(part) for part in arguments]], capture_output=True,
                            text=True, timeout=PROCESS_TIMEOUT_S)
    if result.returncode != 0:
        sys.stderr.write(result.stderr)
        raise RuntimeError("openssl " + str(arguments[0]) + " failed")


def ssl_leaf(work, name, key_kind, root):
    key = work / (name + ".key")
    certificate = work / (name + ".pem")
    algorithm = ["-newkey", "rsa:2048"]
    if key_kind.startswith("p256"):
        algorithm = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256"]
    openssl("req", "-x509", "-CA", root[0], "-CAkey", root[1], *algorithm, "-nodes",
            "-keyout", key, "-out", certificate, "-subj", "/CN=" + name, "-days", "3650",
            "-addext", "subjectAltName=DNS:" + SSL_NAME,
            "-addext", "basicConstraints=critical,CA:FALSE",
            "-addext", "keyUsage=critical,digitalSignature")
    if key_kind == "rsa-pkcs1":
        openssl("pkey", "-in", key, "-traditional", "-out", work / (name + ".pkcs1.key"))
        key = work / (name + ".pkcs1.key")
    if key_kind == "p256-sec1":
        openssl("ec", "-in", key, "-out", work / (name + ".sec1.key"))
        key = work / (name + ".sec1.key")
    return certificate, key


def ssl_root(work, name):
    root = (work / (name + ".pem"), work / (name + ".key"))
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", root[1],
            "-out", root[0], "-subj", "/CN=" + name, "-days", "3650",
            "-addext", "basicConstraints=critical,CA:TRUE",
            "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    return root


def ssl_hashes(created, mode, zig_role):
    if mode == "v1":
        return created["v1"]
    if mode == "v2":
        return created["v2_truncated"]
    if zig_role == "dial":
        return created["v2_truncated"] + ":" + created["v1"]
    return created["v1"] + ":" + created["v2_truncated"]


def ssl_row(arguments, reference, fixture, row, index):
    mode, zig_role, key_kind = row
    work = Path(arguments.work)
    created = fixture["torrents"][mode]
    certificate, key = ssl_leaf(work, "zig-" + str(index), key_kind, fixture["root"])
    hashes = ssl_hashes(created, mode, zig_role)
    lt_cert, lt_key = fixture["libtorrent"]
    payload = fixture["payload"]
    if zig_role == "dial":
        cpp = Process("libtorrent", [reference, "seed", created["path"], fixture["seed"],
                                     lt_cert, lt_key, fixture["dh"], 0, payload])
        port = cpp.first_event()["port"]
        zig = Process("zig", [arguments.probe, "dial", "127.0.0.1:" + str(port), hashes,
                              fixture["root"][0], certificate, key, SSL_NAME, payload,
                              "download"])
    else:
        directory = work / ("download-" + str(index))
        directory.mkdir()
        zig = Process("zig", [arguments.probe, "accept", "127.0.0.1:0", hashes,
                              fixture["root"][0], certificate, key, SSL_NAME, payload, "seed"])
        port = zig.first_event()["port"]
        cpp = Process("libtorrent", [reference, "download", created["path"], directory,
                                     lt_cert, lt_key, fixture["dh"], port, payload])
    results = [zig.finish(), cpp.finish()]
    zig_verdict = results[0]["verdict"] or {}
    cpp_verdict = results[1]["verdict"] or {}
    ok = all(passed(result) for result in results)
    ok = ok and zig_verdict.get("sha256") == fixture["sha256"] and zig_verdict.get("tls")
    ok = ok and cpp_verdict.get("observed_ssl") is True
    return {"torrent": mode, "zig": zig_role, "zig_key": key_kind, "sni_hashes": hashes,
            "verdict": "passed" if ok else "failed", "processes": results}


def ssl_untrusted(arguments, reference, fixture):
    work = Path(arguments.work)
    stranger = ssl_root(work, "stranger-root")
    certificate, key = ssl_leaf(work, "stranger", "p256-sec1", stranger)
    created = fixture["torrents"]["v1"]
    lt_cert, lt_key = fixture["libtorrent"]
    cpp = Process("libtorrent", [reference, "seed", created["path"], fixture["seed"],
                                 lt_cert, lt_key, fixture["dh"], 0, fixture["payload"]])
    port = cpp.first_event()["port"]
    zig = Process("zig", [arguments.probe, "dial", "127.0.0.1:" + str(port), created["v1"],
                          fixture["root"][0], certificate, key, SSL_NAME, fixture["payload"],
                          "download"])
    zig_result = zig.finish()
    cpp.handle.kill()
    cpp_result = cpp.finish()
    refused = zig_result["exit_code"] != 0 and not passed(cpp_result)
    return {"case": "zig certificate from another root", "verdict":
            "passed" if refused else "failed", "processes": [zig_result, cpp_result]}


def ssl_fixture(reference, work):
    payload = bytes((index * 37 + 11) % 251 for index in range(PAYLOAD_BYTES))
    seed = work / "seed"
    seed.mkdir()
    (seed / SSL_NAME).write_bytes(payload)
    payload_path = work / "expected.bin"
    payload_path.write_bytes(payload)
    root = ssl_root(work, "torrent-root")
    libtorrent = ssl_leaf(work, "libtorrent", "rsa-pkcs8", root)
    dh = work / "dh.pem"
    openssl("genpkey", "-genparam", "-algorithm", "DH", "-pkeyopt", "group:ffdhe2048",
            "-out", dh)
    torrents = {}
    for mode in ("v1", "v2", "hybrid"):
        path = work / (mode + ".torrent")
        created = run_json([reference, "create", seed / SSL_NAME, root[0], mode,
                            PIECE_BYTES, path], "libtorrent create_torrent " + mode)
        created["path"] = path
        torrents[mode] = created
    return {"payload": payload_path, "seed": seed, "root": root, "libtorrent": libtorrent,
            "dh": dh,
            "torrents": torrents, "sha256": hashlib.sha256(payload).hexdigest()}


def run_ssl(arguments, work):
    reference = work / "ssl_libtorrent"
    identity = compile_reference(arguments.source, reference)
    fixture = ssl_fixture(reference, work)
    rows = []
    for index, row in enumerate(SSL_ROWS):
        result = ssl_row(arguments, reference, fixture, row, index)
        log("ssl " + row[0] + " zig " + row[1] + " (" + row[2] + "): " + result["verdict"])
        rows.append(result)
    negative = ssl_untrusted(arguments, reference, fixture)
    log("ssl untrusted zig certificate refused: " + negative["verdict"])
    ok = all(row["verdict"] == "passed" for row in rows) and negative["verdict"] == "passed"
    torrents = {mode: {key: str(value) if key == "path" else value
                       for key, value in created.items()}
                for mode, created in fixture["torrents"].items()}
    return {"reference": identity, "torrents": torrents, "payload_sha256": fixture["sha256"],
            "payload_bytes": PAYLOAD_BYTES, "rows": rows, "untrusted": negative,
            "verdict": "passed" if ok else "failed"}


RUNNERS = {"mse": run_mse, "ip-filter": run_ip_filter, "holepunch": run_holepunch,
           "resume": run_resume, "settings": run_settings, "ssl": run_ssl}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("suite", choices=sorted(RUNNERS))
    parser.add_argument("--probe", required=True)
    parser.add_argument("--source", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--evidence")
    parser.add_argument("--script")
    arguments = parser.parse_args()
    work = Path(arguments.work)
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    try:
        report = RUNNERS[arguments.suite](arguments, work)
    except Skip as reason:
        report = {"verdict": "skipped", "reason": str(reason)}
        log("SKIPPED " + arguments.suite + ": " + str(reason))
    report = {"suite": arguments.suite, **report}
    text = json.dumps(report, indent=2) + "\n"
    (work / "verdict.json").write_text(text)
    if arguments.evidence:
        Path(arguments.evidence).parent.mkdir(parents=True, exist_ok=True)
        Path(arguments.evidence).write_text(text)
    summary = {key: report[key] for key in ("suite", "verdict") if key in report}
    print(json.dumps(summary), flush=True)
    log(arguments.suite + " verdict: " + report["verdict"] + " (" + str(work / "verdict.json")
        + ")")
    return 1 if report["verdict"] == "failed" else 0


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())
