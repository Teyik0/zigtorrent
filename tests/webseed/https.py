import argparse
import hashlib
import json
import pathlib
import socket
import ssl
import subprocess
import tempfile
import threading
import time


def serve(listener, context, response, delay, errors, requests):
    try:
        listener.settimeout(8)
        connection, _ = listener.accept()
        with connection:
            if context:
                try:
                    connection = context.wrap_socket(connection, server_side=True)
                except ssl.SSLError:
                    return
            with connection:
                connection.settimeout(8)
                request = bytearray()
                while not request.endswith(b"\r\n\r\n"):
                    fragment = connection.recv(1)
                    if not fragment:
                        return
                    request.extend(fragment)
                    if len(request) > 4096:
                        raise ValueError("oversized request")
                requests.append(bytes(request))
                time.sleep(delay)
                try:
                    connection.sendall(response)
                except (BrokenPipeError, ConnectionResetError):
                    pass
                if context:
                    try:
                        connection.unwrap()
                    except (ssl.SSLError, OSError):
                        pass
    except Exception as error:
        errors.append(repr(error))


def run_case(binary, directory, case):
    name, secure, host, expected, status, headers, body, delay = case
    context = None
    if secure:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_3
        context.load_cert_chain(directory / "chain.pem", directory / "leaf_key.pem")
    response = (f"HTTP/1.1 {status}\r\n{headers}\r\n".encode() + body)
    errors, requests = [], []
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        port = listener.getsockname()[1]
        worker = threading.Thread(target=serve, args=(
            listener, context, response, delay, errors, requests))
        worker.start()
        scheme = "https" if secure else "http"
        try:
            result = subprocess.run([
                str(binary), f"{scheme}://{host}:{port}/file", f"127.0.0.1:{port}",
                expected, "200" if delay else "3000",
            ], capture_output=True, text=True, timeout=10)
        except subprocess.TimeoutExpired:
            result = None
        finally:
            worker.join(9)
    privacy = all(request.startswith(b"GET /file HTTP/1.1\r\n") and
                  b"Range: bytes=2-4\r\n" in request and
                  b"info_hash" not in request and b"peer_id" not in request and
                  b"Authorization:" not in request for request in requests)
    passed = (result is not None and result.returncode == 0 and not errors and
              not worker.is_alive() and privacy)
    if expected != "CertificateHostMismatch":
        passed = passed and len(requests) == 1
    return {"name": name, "passed": passed, "worker_errors": errors,
            "requests": len(requests), "privacy": privacy,
            "returncode": result.returncode if result else None,
            "stderr": result.stderr if result else "process timeout"}


def test_cases():
    framing = "Content-Length: 3\r\nContent-Range: bytes 2-4/8\r\n"
    cases = []
    for secure in (False, True):
        prefix = "https" if secure else "http"
        for name, expected, status, headers, body, delay in [
            ("range", "ok", "206 Partial Content", framing, b"cde", 0),
            ("redirect", "RedirectRejected", "302 Found",
             "Location: http://127.0.0.1/\r\n", b"", 0),
            ("shifted", "InvalidRange", "206 Partial Content",
             framing.replace("2-4", "1-3"), b"bcd", 0),
            ("truncated", "TruncatedBody", "206 Partial Content", framing, b"cd", 0),
            ("ignored", "StatusRejected", "200 OK", "Content-Length: 8\r\n", b"abcdefgh", 0),
            ("encoded", "EncodingUnsupported", "206 Partial Content",
             framing + "Content-Encoding: gzip\r\n", b"cde", 0),
            ("length", "InvalidLength", "206 Partial Content",
             framing.replace("Length: 3", "Length: 4"), b"cde", 0),
            ("duplicate-length", "InvalidLength", "206 Partial Content",
             framing + "Content-Length: 3\r\n", b"cde", 0),
            ("total", "InvalidRange", "206 Partial Content",
             framing.replace("/8", "/9"), b"cde", 0),
            ("missing-range", "MissingRangeHeaders", "206 Partial Content",
             "Content-Length: 3\r\n", b"cde", 0),
            ("deadline", "Timeout", "206 Partial Content", framing, b"cde", 0.5),
        ]:
            cases.append((prefix + "-" + name, secure, "localhost", expected,
                          status, headers, body, delay))
    cases.append(("https-hostname", True, "wrong.invalid", "CertificateHostMismatch",
                  "206 Partial Content", framing, b"cde", 0))
    return cases


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path)
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    root = pathlib.Path(__file__).resolve().parents[2]
    profile = root / "src/crypto/testing/tls_profiles/p256"
    inputs = [binary, profile / "leaf.pem", profile / "issuer.pem",
              profile / "leaf_key.pem", profile / "root.der"]
    before = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs}
    cases = test_cases()
    with tempfile.TemporaryDirectory(prefix="zigtorrent-webseed-") as temporary:
        directory = pathlib.Path(temporary)
        (directory / "chain.pem").write_bytes(
            (profile / "leaf.pem").read_bytes() + (profile / "issuer.pem").read_bytes())
        (directory / "leaf_key.pem").write_bytes((profile / "leaf_key.pem").read_bytes())
        reports = [run_case(binary, directory, case) for case in cases]
    unchanged = all(hashlib.sha256(path.read_bytes()).hexdigest() == before[str(path)]
                    for path in inputs)
    passed = unchanged and all(report["passed"] for report in reports)
    verdict = {"passed": passed, "inputs_unchanged": unchanged,
               "inputs_sha256": before, "cases": reports}
    encoded = json.dumps(verdict, indent=2) + "\n"
    if args.output:
        with args.output.open("x") as output:
            output.write(encoded)
    print(encoded, end="")
    raise SystemExit(0 if passed else 1)


if __name__ == "__main__":
    main()
