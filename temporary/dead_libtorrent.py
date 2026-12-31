#!/usr/bin/env python3
import argparse
import gc
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import warnings

import libtorrent as lt

WAIT_S = 120.0
INFLIGHT_WINDOW_MS = 1000.0


def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument("--protocol", choices=["http", "udp"], required=True)
    parser.add_argument("--layout", choices=["tiers", "one_tier"], required=True)
    parser.add_argument("--mode", choices=["default", "all"], required=True)
    parser.add_argument("--silent", type=int, default=10)
    parser.add_argument("--live-position", choices=["first", "last"], default="last")
    parser.add_argument("--label", default="libtorrent")
    arguments = parser.parse_args()
    if arguments.silent < 0:
        parser.error("--silent must be non-negative")
    return arguments


def create_torrent(arguments, urls, directory):
    seed_path = os.path.join(directory, "seed.bin")
    with open(seed_path, "wb") as file:
        file.write(b"\x07" * 16_384)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", DeprecationWarning)
        storage = lt.file_storage()
        storage.add_file("seed.bin", 16_384)
        creator = lt.create_torrent(storage, piece_size=16_384)
    if arguments.layout == "tiers":
        for tier, url in enumerate(urls):
            creator.add_tracker(url, tier)
    else:
        for url in urls:
            creator.add_tracker(url, 0)
    lt.set_piece_hashes(creator, directory)
    entry = creator.generate()
    torrent_bytes = lt.bencode(entry)
    return torrent_bytes, entry


def start_reader(child, live_index, events, events_lock, state, errors):
    def reader():
        try:
            for line in child.stdout:
                received = time.monotonic()
                text = line.strip()
                if not text:
                    continue
                try:
                    parsed = json.loads(text)
                except Exception as error:
                    errors.append(error)
                    continue
                if (
                    not isinstance(parsed, dict)
                    or not isinstance(parsed.get("tracker"), int)
                    or not isinstance(parsed.get("kind"), str)
                    or not isinstance(parsed.get("event"), str)
                    or not isinstance(parsed.get("ms"), (int, float))
                ):
                    errors.append(ValueError("InvalidTrackerEvent"))
                    continue
                with events_lock:
                    seq = state["seq"]
                    state["seq"] += 1
                    events.append((parsed, received, seq))
                    if (
                        state["measuring"]
                        and parsed["tracker"] == live_index
                        and parsed["kind"] == "announce"
                        and parsed["event"] == "started"
                        and state["live_started"] is None
                    ):
                        state["live_started"] = received
        except Exception as error:
            errors.append(error)

    thread = threading.Thread(target=reader, daemon=True)
    thread.start()
    return thread


def main():
    arguments = parse_arguments()
    print(f"LIBTORRENT_VERSION {lt.__version__}", flush=True)
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dead_trackers.py")
    child = None
    session = None
    handle = None
    directory = None
    try:
        child = subprocess.Popen(
            [
                sys.executable,
                script,
                "--protocol",
                arguments.protocol,
                "--silent",
                str(arguments.silent),
                "--live-position",
                arguments.live_position,
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=None,
            text=True,
            bufsize=1,
        )
        startup_line = child.stdout.readline()
        if not startup_line:
            raise RuntimeError("tracker_startup_missing")
        startup = json.loads(startup_line)
        urls = startup["urls"]
        live_index = startup["live"]
        expected_live = 0 if arguments.live_position == "first" else arguments.silent
        if not isinstance(urls, list) or len(urls) != arguments.silent + 1:
            raise RuntimeError("tracker_startup_urls")
        if live_index != expected_live:
            raise RuntimeError("tracker_live_index")

        events = []
        events_lock = threading.Lock()
        state = {"measuring": False, "live_started": None, "seq": 0}
        errors = []
        start_reader(child, live_index, events, events_lock, state, errors)

        mode_all = arguments.mode == "all"
        settings = {
            "listen_interfaces": "127.0.0.1:0",
            "enable_dht": False,
            "enable_lsd": False,
            "enable_upnp": False,
            "enable_natpmp": False,
            "announce_to_all_tiers": mode_all,
            "announce_to_all_trackers": mode_all,
            "ssrf_mitigation": True,
            "allow_multiple_connections_per_ip": True,
        }
        session = lt.session(settings)
        actual = session.get_settings()
        meta = {
            "version": lt.__version__,
            "tracker_completion_timeout": actual.get("tracker_completion_timeout"),
            "tracker_receive_timeout": actual.get("tracker_receive_timeout"),
            "max_concurrent_http_announces": actual.get("max_concurrent_http_announces"),
            "ssrf_mitigation": actual.get("ssrf_mitigation"),
            "allow_multiple_connections_per_ip": actual.get("allow_multiple_connections_per_ip"),
            "announce_to_all_tiers": actual.get("announce_to_all_tiers"),
            "announce_to_all_trackers": actual.get("announce_to_all_trackers"),
            "listen_interfaces": actual.get("listen_interfaces"),
            "enable_dht": actual.get("enable_dht"),
            "enable_lsd": actual.get("enable_lsd"),
            "enable_upnp": actual.get("enable_upnp"),
            "enable_natpmp": actual.get("enable_natpmp"),
        }
        print("LIBTORRENT_SETTINGS " + json.dumps(meta, separators=(",", ":")), flush=True)

        directory = tempfile.mkdtemp(prefix="dead-lt-")
        torrent_bytes, entry = create_torrent(arguments, urls, directory)
        announce_list = entry.get(b"announce-list", [])
        tier_sizes = [len(tier) for tier in announce_list]
        if tier_sizes != [] or len(urls) != 1:
            if arguments.layout == "tiers":
                if tier_sizes != [1] * len(urls):
                    raise RuntimeError(f"unexpected_announce_list:{tier_sizes}")
            elif tier_sizes != [len(urls)]:
                raise RuntimeError(f"unexpected_announce_list:{tier_sizes}")

        torrent_info = lt.torrent_info(torrent_bytes)
        add_params = lt.add_torrent_params()
        add_params.ti = torrent_info
        add_params.save_path = directory
        add_params.flags |= lt.torrent_flags.seed_mode
        add_params.flags &= ~lt.torrent_flags.paused
        add_params.flags &= ~lt.torrent_flags.auto_managed

        t0 = time.monotonic()
        with events_lock:
            state["measuring"] = True
        handle = session.add_torrent(add_params)
        deadline = t0 + WAIT_S
        while True:
            if errors:
                raise errors[0]
            with events_lock:
                live_seen = state["live_started"]
            if live_seen is not None or time.monotonic() >= deadline:
                break
            if child.poll() is not None:
                raise RuntimeError("tracker_exit")
            time.sleep(0.02)

        with events_lock:
            live_seen = state["live_started"]
            snapshot = list(events)
        if errors:
            raise errors[0]
        ms = None if live_seen is None else round((live_seen - t0) * 1000.0, 1)
        first = {}
        for event, _, seq in snapshot:
            tracker = event["tracker"]
            if tracker < 0 or tracker >= len(urls):
                continue
            value = float(event["ms"])
            if tracker not in first or value < first[tracker][0]:
                first[tracker] = (value, seq)
        contact_order = sorted(first.keys(), key=lambda index: (first[index][0], first[index][1], index))
        silent_times = sorted(
            first[index][0]
            for index in first
            if index != live_index and index < len(urls)
        )
        silent_inflight_max = 0
        left = 0
        for right in range(len(silent_times)):
            while silent_times[right] - silent_times[left] > INFLIGHT_WINDOW_MS:
                left += 1
            silent_inflight_max = max(silent_inflight_max, right - left + 1)

        result = {
            "label": arguments.label,
            "protocol": arguments.protocol,
            "layout": arguments.layout,
            "mode": arguments.mode,
            "silent": arguments.silent,
            "live_position": arguments.live_position,
            "live_index": live_index,
            "ms": ms,
            "silent_inflight_max": silent_inflight_max,
            "inflight_window_ms": int(INFLIGHT_WINDOW_MS),
            "contact_order": contact_order,
            "silent_contacted": len(silent_times),
            "events_total": len(snapshot),
            "libtorrent_version": lt.__version__,
            "tracker_completion_timeout": actual.get("tracker_completion_timeout"),
            "tracker_receive_timeout": actual.get("tracker_receive_timeout"),
            "ssrf_mitigation": actual.get("ssrf_mitigation"),
            "allow_multiple_connections_per_ip": actual.get("allow_multiple_connections_per_ip"),
        }
        print("RESULT " + json.dumps(result, separators=(",", ":")), flush=True)
    finally:
        if session is not None:
            try:
                if handle is not None:
                    session.remove_torrent(handle)
            except Exception:
                pass
            try:
                del session
                gc.collect()
            except Exception:
                pass
        if child is not None:
            try:
                if child.stdin is not None:
                    child.stdin.close()
            except Exception:
                pass
            try:
                child.wait(timeout=2)
            except Exception:
                try:
                    child.kill()
                except Exception:
                    pass
        if directory is not None:
            shutil.rmtree(directory, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        traceback.print_exc()
        sys.exit(1)
