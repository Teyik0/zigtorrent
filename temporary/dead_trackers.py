#!/usr/bin/env python3
import argparse
import json
import os
import socket
import struct
import sys
import threading
import time
import urllib.parse

PROCESS_START = time.monotonic()
OUTPUT_LOCK = threading.Lock()
CONNECTION_ID = 0x0123456789ABCDEF
ANNOUNCE_RESPONSE = b"d8:intervali1800e5:peers0:e"


def log_event(tracker_index, kind, event):
    record = {
        "tracker": tracker_index,
        "kind": kind,
        "event": event,
        "ms": round((time.monotonic() - PROCESS_START) * 1000.0, 3),
    }
    line = json.dumps(record, separators=(",", ":")) + "\n"
    try:
        with OUTPUT_LOCK:
            sys.stdout.write(line)
            sys.stdout.flush()
    except OSError:
        pass


class HttpTracker:
    def __init__(self, index, live):
        self.index = index
        self.live = live
        self.stop = threading.Event()
        self.connections = set()
        self.connections_lock = threading.Lock()
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.socket.bind(("127.0.0.1", 0))
        self.socket.listen(128)
        self.socket.settimeout(0.2)
        self.port = self.socket.getsockname()[1]
        self.url = f"http://127.0.0.1:{self.port}/announce"
        self.thread = threading.Thread(target=self.accept_loop, daemon=True)
        self.thread.start()

    def accept_loop(self):
        while not self.stop.is_set():
            try:
                connection, _ = self.socket.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            log_event(self.index, "connect", "connect")
            worker = threading.Thread(
                target=self.handle_connection,
                args=(connection,),
                daemon=True,
            )
            worker.start()

    def handle_connection(self, connection):
        with self.connections_lock:
            self.connections.add(connection)
        try:
            data = b""
            while b"\r\n\r\n" not in data and len(data) < 65536:
                chunk = connection.recv(4096)
                if not chunk:
                    break
                data += chunk
            if data:
                event = self.request_event(data)
                log_event(self.index, "announce", event)
                if self.live:
                    response = (
                        b"HTTP/1.1 200 OK\r\n"
                        b"Content-Type: text/plain\r\n"
                        + f"Content-Length: {len(ANNOUNCE_RESPONSE)}\r\n".encode("ascii")
                        + b"Connection: close\r\n\r\n"
                        + ANNOUNCE_RESPONSE
                    )
                    try:
                        connection.sendall(response)
                    except OSError:
                        pass
                else:
                    self.hold_connection(connection)
        except OSError:
            pass
        finally:
            with self.connections_lock:
                self.connections.discard(connection)
            try:
                connection.close()
            except OSError:
                pass

    @staticmethod
    def request_event(data):
        first_line = data.split(b"\r\n", 1)[0].decode("latin1", errors="replace")
        parts = first_line.split(" ")
        target = parts[1] if len(parts) > 1 else ""
        query = urllib.parse.urlsplit(target).query
        params = urllib.parse.parse_qs(query, keep_blank_values=True)
        value = params.get("event", ["none"])
        return value[0] if value and value[0] else "none"

    def hold_connection(self, connection):
        connection.settimeout(0.2)
        while not self.stop.is_set():
            try:
                chunk = connection.recv(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not chunk:
                break

    def close(self):
        self.stop.set()
        try:
            self.socket.close()
        except OSError:
            pass
        with self.connections_lock:
            connections = list(self.connections)
        for connection in connections:
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                connection.close()
            except OSError:
                pass
        self.thread.join(timeout=1.0)


class UdpTracker:
    def __init__(self, index, live):
        self.index = index
        self.live = live
        self.stop = threading.Event()
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.socket.bind(("127.0.0.1", 0))
        self.socket.settimeout(0.2)
        self.port = self.socket.getsockname()[1]
        self.url = f"udp://127.0.0.1:{self.port}/announce"
        self.thread = threading.Thread(target=self.receive_loop, daemon=True)
        self.thread.start()

    def receive_loop(self):
        while not self.stop.is_set():
            try:
                data, address = self.socket.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                self.handle_packet(data, address)
            except OSError:
                pass

    def handle_packet(self, data, address):
        if len(data) < 16:
            return
        action, transaction = struct.unpack("!II", data[8:16])
        if action == 0:
            log_event(self.index, "connect", "connect")
            if self.live:
                response = struct.pack("!IIQ", 0, transaction, CONNECTION_ID)
                self.socket.sendto(response, address)
            return
        if action != 1 or len(data) < 98:
            return
        event_code = struct.unpack("!I", data[80:84])[0]
        event = {0: "none", 1: "completed", 2: "started", 3: "stopped"}.get(
            event_code, f"unknown_{event_code}"
        )
        log_event(self.index, "announce", event)
        if self.live:
            response = struct.pack("!IIIII", 1, transaction, 1800, 0, 0)
            self.socket.sendto(response, address)

    def close(self):
        self.stop.set()
        try:
            self.socket.close()
        except OSError:
            pass
        self.thread.join(timeout=1.0)


def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument("--protocol", choices=["http", "udp"], required=True)
    parser.add_argument("--silent", type=int, default=10)
    parser.add_argument("--live-position", choices=["first", "last"], default="last")
    arguments = parser.parse_args()
    if arguments.silent < 0:
        parser.error("--silent must be non-negative")
    return arguments


def main():
    arguments = parse_arguments()
    total = arguments.silent + 1
    live_index = 0 if arguments.live_position == "first" else arguments.silent
    tracker_class = HttpTracker if arguments.protocol == "http" else UdpTracker
    trackers = []
    urls = []
    for index in range(total):
        tracker = tracker_class(index, index == live_index)
        trackers.append(tracker)
        urls.append(tracker.url)
    startup = json.dumps({"urls": urls, "live": live_index}, separators=(",", ":"))
    sys.stdout.write(startup + "\n")
    sys.stdout.flush()
    try:
        while os.read(sys.stdin.fileno(), 4096):
            pass
    except (OSError, KeyboardInterrupt):
        pass
    finally:
        for tracker in trackers:
            tracker.close()


if __name__ == "__main__":
    main()
