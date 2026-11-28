import argparse
import os
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from libtorrent_interop import LIBTORRENT_VERSION, Skip, compile_reference, sha256_file


def log(message):
    print("[libtorrent-reference] " + message, file=sys.stderr, flush=True)


def cached_driver(source, cache):
    cache.mkdir(parents=True, exist_ok=True)
    key = sha256_file(source)[:24] + "-" + LIBTORRENT_VERSION
    driver = cache / (Path(source).stem + "-" + key)
    if driver.is_file() and os.access(driver, os.X_OK):
        log("reuse " + str(driver))
        return driver
    staging = cache / (driver.name + ".tmp-" + str(os.getpid()))
    compile_reference(source, staging)
    os.replace(staging, driver)
    return driver


def main():
    separator = sys.argv.index("--") if "--" in sys.argv else len(sys.argv)
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--source", required=True)
    parser.add_argument("--cache", required=True)
    parser.add_argument("--reference", default="")
    arguments = parser.parse_args(sys.argv[1:separator])
    command = sys.argv[separator + 1:]
    if not command:
        parser.error("missing command after --")
    driver = arguments.reference
    if not driver:
        try:
            driver = str(cached_driver(Path(arguments.source), Path(arguments.cache)))
        except Skip as reason:
            log("SKIPPED " + arguments.name + ": " + str(reason))
            print('{"step":"' + arguments.name + '","verdict":"skipped"}', flush=True)
            return 0
    log(arguments.name + " driver: " + driver)
    return subprocess.run(command + ["--reference=" + str(Path(driver).resolve())]).returncode


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    sys.exit(main())
