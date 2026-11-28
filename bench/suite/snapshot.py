import gzip
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile

root = Path.cwd()
output = Path(sys.argv[1]).resolve()
paths = set()
for folder in ["src", "sdk/src", "sdk/scripts", "sdk/types", "sdk/tests", "tests", "bench"]:
    for path in (root / folder).rglob("*"):
        if not path.is_file() or path.is_symlink() or "/results/" in path.as_posix():
            continue
        if path.suffix in {".zig", ".ts", ".mjs", ".cc", ".hpp", ".py"}:
            paths.add(path)
        elif path.name == "CMakeLists.txt":
            paths.add(path)
        elif ((folder == "src" and "testing" in path.relative_to(root).parts) or
              (folder in {"tests", "sdk/tests"} and "fixtures" in path.relative_to(root).parts)):
            paths.add(path)
        elif path.name.startswith("tsconfig") and path.suffix == ".json":
            paths.add(path)
        elif path.name == "package.json" and folder.startswith("sdk/"):
            paths.add(path)
for name in ["AGENTS.md", "build.zig", "build.zig.zon", "sdk/package.json", "sdk/tsconfig.json",
             "sdk/bun.lock", "bench/suite/method.json"]:
    paths.add(root / name)
records = []
with (output / "source.tar.gz").open("wb") as raw:
    with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, filename="") as compressed:
        with tarfile.open(fileobj=compressed, mode="w|") as archive:
            for path in sorted(paths):
                data = path.read_bytes()
                name = path.relative_to(root).as_posix()
                member = tarfile.TarInfo(name)
                member.size = len(data)
                member.mode = 0o644
                member.mtime = 0
                archive.addfile(member, io.BytesIO(data))
                records.append({"path": name, "sha256": hashlib.sha256(data).hexdigest()})
manifest = {"git_head": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
    "git_status": subprocess.check_output(["git", "status", "--short"], text=True),
    "source_content_only": True,
    "archive_sha256": hashlib.sha256((output / "source.tar.gz").read_bytes()).hexdigest(),
    "files": records}
(output / "source-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
