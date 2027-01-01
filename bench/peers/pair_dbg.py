#!/usr/bin/env python3
import argparse
import json
import os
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
    received = {}
    while True:
        finished = handle.status().is_seeding
        for peer in handle.get_peer_info():
            key = f"{peer.ip[0]}:{peer.ip[1]}"
            received[key] = max(received.get(key, 0), peer.total_download)
        if finished:
            break
        time.sleep(.05)
    print(json.dumps({"received": received}), flush=True)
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
    name, _, paths = client.partition("=")
    output = folder / f"output-{index}"
    if name == "libtorrent":
        output.mkdir()
        return [sys.executable, "-W", "ignore", __file__, "libtorrent-client",
                folder / "torrent", output]
    addon, _, sdk = paths.partition(",")
    return ["bun", HERE / "pair_client_dbg.ts", Path(sdk or options.sdk).resolve(),
            Path(addon).resolve(), folder / "torrent", magnet, output]


def read_message(process):
    line = process.stdout.readline()
    if not line:
        raise RuntimeError("the client stopped")
    return json.loads(line)


def downloaded(output):
    files = [path for path in (output, *output.rglob("*")) if path.is_file()]
    return files[0].read_bytes() if len(files) == 1 else None


class Client:
    def __init__(self, options, text, folder, magnet, index):
        self.name = text.partition("=")[0]
        self.output = folder / f"output-{index}"
        self.seconds = None
        self.received = {}
        with open(options.log, "a") as errors:
            self.process = subprocess.Popen(
                list(map(str, client_command(options, text, folder, magnet, index))),
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors, text=True)

    def start(self, peers):
        self.started = time.monotonic()
        self.process.stdin.write(" ".join(peers) + "\n")
        self.process.stdin.flush()
        self.wait = threading.Thread(target=self.finish, daemon=True)
        self.wait.start()

    def finish(self):
        try:
            self.received = read_message(self.process)["received"]
            self.seconds = time.monotonic() - self.started
        except (RuntimeError, ValueError):
            pass

    def result(self, seed, size):
        from_seed = self.received.get(seed, 0)
        total = sum(self.received.values())
        return {"name": self.name, "seconds": self.seconds, "from_seed": from_seed / size,
                "from_other": (total - from_seed) / size, "twice": (total - size) / size}


def watch(source, started, samples):
    peers = [peer.pieces for peer in source.get_peer_info()]
    if len(peers) != 2:
        return
    first, second = (sum(pieces) for pieces in peers)
    common = sum(a and b for a, b in zip(*peers))
    samples.append([round(time.monotonic() - started), first, second, common])


def measure(options, pair, version, delay_s):
    with tempfile.TemporaryDirectory(prefix="pair-", dir=options.output) as text:
        folder = Path(text)
        info = create(folder, version, options.size_mib, options.piece_kib)
        seeder = session(upload_rate_limit=options.rate_kib * 1024)
        source = seeder.add_torrent({
            "ti": info, "save_path": str(folder / "source"), "flags": lt.torrent_flags.seed_mode})
        magnet = magnet_link(info)
        clients = [Client(options, name, folder, magnet, index)
                   for index, name in enumerate(pair)]
        try:
            addresses = [read_message(client.process)["address"] for client in clients]
            seed = f"127.0.0.1:{seeder.listen_port()}"
            started = time.monotonic()
            clients[0].start([seed])
            time.sleep(delay_s)
            clients[1].start([seed, addresses[0]])
            samples = []
            while any(client.wait.is_alive() for client in clients):
                if time.monotonic() - started > options.timeout_s:
                    break
                watch(source, started, samples)
                time.sleep(2)
            expected = (folder / "source/data").read_bytes()
            same = all(client.seconds is not None and downloaded(client.output) == expected
                       for client in clients)
            size = info.total_size()
            return {
                "failed": not same,
                "seed_copies": source.status().total_payload_upload / size,
                "last_s": max((client.started - started + client.seconds for client in clients
                               if client.seconds is not None), default=None),
                "clients": [client.result(seed, size) for client in clients],
                "pieces": [info.num_pieces(), samples],
            }
        finally:
            for client in clients:
                client.process.kill()
                client.process.wait()


def run_round(options, version, delay_s, index):
    pairs = [text.split("+") for text in options.pairs]
    jobs = []
    for pair in pairs:
        names = [options.clients[name] for name in (pair if index % 2 == 0 else pair[::-1])]
        command = [sys.executable, "-W", "ignore", __file__, "one", "--version", version,
                   "--delay-s", delay_s, *forwarded(options), *names]
        jobs.append(subprocess.Popen(list(map(str, command)), stdout=subprocess.PIPE, text=True))
    for text, job in zip(options.pairs, jobs):
        line, _ = job.communicate()
        row = json.loads(line) if job.returncode == 0 else {"failed": True}
        print(json.dumps({"round": index, "version": version, "delay_s": delay_s, "pair": text,
                          **row}), flush=True)


def forwarded(options):
    names = ("size_mib", "piece_kib", "rate_kib", "timeout_s", "sdk", "log")
    values = [value for name in names
              for value in (f"--{name.replace('_', '-')}", getattr(options, name))]
    return [*values, *(["--output", options.output] if options.output else [])]


def add_shared(parser):
    parser.add_argument("--size-mib", type=int, default=256)
    parser.add_argument("--piece-kib", type=int, default=256)
    parser.add_argument("--rate-kib", type=int, default=4096)
    parser.add_argument("--timeout-s", type=int, default=400)
    parser.add_argument("--sdk", default=HERE.parent.parent / "sdk/src/index.ts")
    parser.add_argument("--output")
    parser.add_argument("--log", default=os.devnull)


def main():
    if sys.argv[1:2] == ["libtorrent-client"]:
        return libtorrent_client(*sys.argv[2:4])
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("one")
    one.add_argument("--version", required=True)
    one.add_argument("--delay-s", type=float, default=0)
    one.add_argument("pair", nargs=2)
    add_shared(one)
    bench = commands.add_parser("run")
    bench.add_argument("--version", action="append", dest="versions")
    bench.add_argument("--delay-s", type=float, action="append", dest="delays")
    bench.add_argument("--rounds", type=int, default=5)
    bench.add_argument("--client", action="append", default=[], metavar="NAME=ADDON[,SDK]")
    bench.add_argument("pairs", nargs="+", metavar="NAME+NAME")
    add_shared(bench)
    options = parser.parse_args()
    if options.command == "one":
        row = measure(options, options.pair, options.version, options.delay_s)
        return print(json.dumps(row), flush=True)
    options.clients = {text.partition("=")[0]: text for text in ["libtorrent", *options.client]}
    print(json.dumps({"libtorrent": lt.__version__, "size_mib": options.size_mib,
                      "piece_kib": options.piece_kib, "rate_kib": options.rate_kib}), flush=True)
    for index in range(options.rounds):
        for version in options.versions or ["v1", "v2", "hybrid"]:
            for delay_s in options.delays or [0, 10]:
                run_round(options, version, delay_s, index)


if __name__ == "__main__":
    main()
