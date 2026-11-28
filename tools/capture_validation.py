import argparse
import errno
import json
import os
from pathlib import Path
import selectors
import signal
import subprocess
import sys
import time


class CaptureTimeout(Exception):
    pass


class CaptureSignal(Exception):
    def __init__(self, number):
        self.number = number


def write_all(stream, data):
    remaining = memoryview(data)
    while remaining:
        count = stream.write(remaining)
        if not count:
            raise OSError(errno.EIO, "Incomplete capture write")
        remaining = remaining[count:]


def open_log(path):
    return path.open("xb", buffering=0)


def stop_child(child):
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        return child.wait(timeout=2)
    except subprocess.TimeoutExpired:
        pass
    finally:
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    return child.wait(timeout=2)


def capture_output(child, streams, timeout_seconds):
    finish = time.monotonic() + timeout_seconds
    with selectors.DefaultSelector() as selected:
        selected.register(child.stdout, selectors.EVENT_READ, "stdout")
        selected.register(child.stderr, selectors.EVENT_READ, "stderr")
        while selected.get_map():
            remaining = finish - time.monotonic()
            if remaining <= 0:
                raise CaptureTimeout()
            for key, _ in selected.select(min(remaining, 0.1)):
                data = os.read(key.fd, 65536)
                if not data:
                    selected.unregister(key.fileobj)
                    continue
                write_all(streams[key.data], data)
                write_all(streams["combined"], data)
        remaining = finish - time.monotonic()
        if remaining <= 0:
            raise CaptureTimeout()
        try:
            return child.wait(timeout=remaining)
        except subprocess.TimeoutExpired as cause:
            raise CaptureTimeout() from cause


def failure_record(cause):
    return {
        "kind": type(cause).__name__,
        "errno": getattr(cause, "errno", None),
        "message": str(cause)[:1024],
    }


def terminal_status(prefix, result):
    pending = Path(str(prefix) + "-status.pending.json")
    path = Path(str(prefix) + "-status.json")
    with pending.open("xb", buffering=0) as stream:
        write_all(stream, (json.dumps(result, indent=2) + "\n").encode())
        os.fsync(stream.fileno())
    os.replace(pending, path)


def capture(workdir, prefix, command, timeout_seconds):
    if timeout_seconds <= 0 or not command:
        raise ValueError("Positive timeout and command required")
    prefix = Path(prefix)
    prefix.parent.mkdir(parents=True, exist_ok=True)
    suffixes = [".stdout.log", ".stderr.log", ".log", "-status.json",
                "-status.pending.json", "-status.reserve"]
    for suffix in suffixes:
        if Path(str(prefix) + suffix).exists():
            raise FileExistsError(str(prefix) + suffix)
    started = time.monotonic()
    streams = {}
    child = None
    failure = None
    timed_out = False
    interrupted = None
    child_code = None
    reserve = Path(str(prefix) + "-status.reserve")
    try:
        with reserve.open("xb", buffering=0) as stream:
            write_all(stream, os.urandom(131072))
            os.fsync(stream.fileno())
        for name, suffix in zip(["stdout", "stderr", "combined"], suffixes[:3]):
            streams[name] = open_log(Path(str(prefix) + suffix))
        child = subprocess.Popen(command, cwd=workdir, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, start_new_session=True)
        child_code = capture_output(child, streams, timeout_seconds)
        for stream in streams.values():
            os.fsync(stream.fileno())
    except CaptureTimeout:
        timed_out = True
    except CaptureSignal as cause:
        interrupted = cause.number
    except OSError as cause:
        failure = failure_record(cause)
    finally:
        if child is not None:
            if failure or timed_out or interrupted:
                child_code = stop_child(child)
            child.stdout.close()
            child.stderr.close()
        for stream in streams.values():
            stream.close()
        reserve.unlink(missing_ok=True)
    result = {
        "command": command, "cwd": str(workdir), "child_exit_code": child_code,
        "exit_code": 74 if failure else (128 + interrupted if interrupted else
                      (124 if timed_out else child_code)),
        "capture_error": failure, "timed_out": timed_out,
        "interrupted_signal": interrupted, "logs_complete": not (
            failure or timed_out or interrupted),
        "elapsed_seconds": time.monotonic() - started,
        "process_group": child.pid if child is not None else None,
    }
    try:
        terminal_status(prefix, result)
    except OSError as cause:
        result["status_write_error"] = failure_record(cause)
        result["exit_code"] = 74
    return result


def interrupt_capture(number, _frame):
    raise CaptureSignal(number)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--timeout-seconds", type=float, required=True)
    parser.add_argument("workdir")
    parser.add_argument("prefix")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    signal.signal(signal.SIGTERM, interrupt_capture)
    signal.signal(signal.SIGINT, interrupt_capture)
    result = capture(options.workdir, options.prefix, options.command, options.timeout_seconds)
    print(json.dumps(result), flush=True)
    return result["exit_code"]


if __name__ == "__main__":
    sys.exit(main())
