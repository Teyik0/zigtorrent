#!/usr/bin/env python3
import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import libtorrent as lt

HERE = Path(__file__).resolve().parent


def session(**settings):
    result = lt.session({
        "listen_interfaces": "127.0.0.1:0", "allow_multiple_connections_per_ip": True,
        "enable_dht": False, "enable_lsd": False, "enable_upnp": False, "enable_natpmp": False,
        "enable_outgoing_utp": False, "enable_incoming_utp": False,
        "out_enc_policy": 2, "in_enc_policy": 2, "rate_limit_ip_overhead": False, **settings,
    }, flags=0)
    classes = lt.ip_filter()
    classes.add_rule("0.0.0.0", "255.255.255.255", 1)
    result.set_peer_class_filter(classes)
    return result


def libtorrent_client(torrent, output):
    client = session()
    print(json.dumps({"address": f"127.0.0.1:{client.listen_port()}"}), flush=True)
    peers = sys.stdin.readline().split()
    handle = client.add_torrent({"ti": lt.torrent_info(torrent), "save_path": output})
    for peer in peers:
        host, port = peer.split(":")
        handle.connect_peer((host, int(port)))
    while not handle.status().is_seeding:
        time.sleep(.005)
    print(json.dumps({"done": True}), flush=True)
    sys.stdin.readline()
    os._exit(0)


def create(folder, version, size_mib, piece_kib):
    (folder / "source").mkdir(parents=True)
    with open(folder / "source/data", "wb") as data:
        for _ in range(size_mib):
            data.write(os.urandom(1 << 20))
    files = lt.file_storage()
    lt.add_files(files, str(folder / "source/data"))
    flags = {"v1": lt.create_torrent.v1_only, "v2": lt.create_torrent.v2_only, "hybrid": 0}
    creator = lt.create_torrent(files, piece_kib * 1024, flags[version])
    lt.set_piece_hashes(creator, str(folder / "source"))
    (folder / "torrent").write_bytes(lt.bencode(creator.generate()))
    return lt.torrent_info(str(folder / "torrent"))


def magnet_link(info):
    hashes = info.info_hashes()
    topics = []
    if hashes.has_v1():
        topics.append(f"xt=urn:btih:{hashes.v1}")
    if hashes.has_v2():
        topics.append(f"xt=urn:btmh:1220{hashes.v2}")
    return "magnet:?" + "&".join(topics)


def client_command(options, client, folder, magnet, index):
    name, _, addon = client.partition("=")
    output = folder / f"output-{index}"
    if name == "libtorrent":
        output.mkdir()
        return [sys.executable, __file__, "libtorrent-client", folder / "torrent", output]
    return ["bun", HERE / "pair_client.ts", options.sdk.resolve(), Path(addon).resolve(),
            folder / "torrent", magnet, output]


def read_message(process):
    line = process.stdout.readline()
    if not line:
        raise RuntimeError("the client stopped")
    return json.loads(line)


def wait_done(process, started, seconds, index):
    try:
        read_message(process)
        seconds[index] = time.monotonic() - started
    except (RuntimeError, ValueError):
        pass


def downloaded(output):
    files = [path for path in (output, *output.rglob("*")) if path.is_file()]
    return files[0].read_bytes() if len(files) == 1 else None


def measure(options, client, version):
    with tempfile.TemporaryDirectory(prefix="pair-", dir=options.output) as text:
        folder = Path(text)
        info = create(folder, version, options.size_mib, options.piece_kib)
        seeder = session(upload_rate_limit=options.rate_kib * 1024)
        source = seeder.add_torrent({
            "ti": info, "save_path": str(folder / "source"), "flags": lt.torrent_flags.seed_mode})
        magnet = magnet_link(info)
        errors = open(options.log, "a")
        processes = [
            subprocess.Popen(list(map(str, client_command(options, client, folder, magnet,
                                                         index))),
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors,
                             text=True)
            for index in range(2)
        ]
        try:
            addresses = [read_message(process)["address"] for process in processes]
            seed = f"127.0.0.1:{seeder.listen_port()}"
            started = time.monotonic()
            for process, peers in zip(processes, ([seed], [seed, addresses[0]])):
                process.stdin.write(" ".join(peers) + "\n")
                process.stdin.flush()
            seconds = [None, None]
            waits = [threading.Thread(target=wait_done, daemon=True,
                                      args=(process, started, seconds, index))
                     for index, process in enumerate(processes)]
            for wait in waits:
                wait.start()
            for wait in waits:
                wait.join(max(0, started + options.timeout_s - time.monotonic()))
            copies = source.status().total_payload_upload / info.total_size()
            expected = (folder / "source/data").read_bytes()
            same = None not in seconds and all(
                downloaded(folder / f"output-{index}") == expected for index in range(2))
            return {"first_s": min(seconds), "last_s": max(seconds), "seed_copies": copies} \
                if same else {"failed": True, "seconds": seconds, "seed_copies": copies}
        finally:
            for process in processes:
                process.kill()
                process.wait()
            errors.close()


def run(options):
    ideal_s = options.size_mib * 1024 / options.rate_kib
    for version in options.versions:
        rows = {client: [] for client in options.clients}
        failed = dict.fromkeys(options.clients, 0)
        for index in range(options.rounds):
            first = index % len(options.clients)
            for client in options.clients[first:] + options.clients[:first]:
                row = measure(options, client, version)
                print(json.dumps({"round": index, "version": version,
                                  "client": client.partition("=")[0], **row}), flush=True)
                if "failed" in row:
                    failed[client] += 1
                else:
                    rows[client].append(row)
        for client in options.clients:
            result = {"version": version, "client": client.partition("=")[0],
                      "rounds": len(rows[client]), "failed": failed[client],
                      "ideal_s": round(ideal_s, 2)}
            for name in ("first_s", "last_s", "seed_copies") if rows[client] else ():
                values = [row[name] for row in rows[client]]
                result[name] = round(statistics.median(values), 2)
                result[f"{name}_range"] = [round(min(values), 2), round(max(values), 2)]
            print(json.dumps({"summary": result}), flush=True)


def parse_client(text):
    name, _, addon = text.partition("=")
    if name != "libtorrent" and not Path(addon).is_file():
        raise argparse.ArgumentTypeError(f"expected libtorrent or NAME=ADDON, got {text}")
    return text


def main():
    if sys.argv[1:2] == ["libtorrent-client"]:
        return libtorrent_client(*sys.argv[2:4])
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", action="append", dest="versions",
                        choices=("v1", "v2", "hybrid"))
    parser.add_argument("--rounds", type=int, default=11)
    parser.add_argument("--size-mib", type=int, default=64)
    parser.add_argument("--piece-kib", type=int, default=256)
    parser.add_argument("--rate-kib", type=int, default=4096)
    parser.add_argument("--timeout-s", type=int, default=180)
    parser.add_argument("--sdk", type=Path, default=HERE.parent.parent / "sdk/src/index.ts")
    parser.add_argument("--output")
    parser.add_argument("--log", default=os.devnull)
    parser.add_argument("clients", nargs="+", type=parse_client)
    options = parser.parse_args()
    options.versions = options.versions or ["v1", "v2"]
    run(options)


if __name__ == "__main__":
    main()
