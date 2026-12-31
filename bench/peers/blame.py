import collections
import re
import subprocess
import sys

KERNEL = (("futex", "futex"), ("recvm", "recv"), ("sendm", "send"), ("sendto", "send"),
          ("poll", "poll"), ("write", "write"), ("schedule", "schedule"))
OWNERS = ("multiplexer.", "stream.", "connection.", "batch_receive.", "swarm.", "piece_stream.",
          "receive.", "sha1.", "sha2.", "files.")

script = subprocess.run(["perf", "script", "-i", sys.argv[1], "-F", "tid,period,ip,sym"],
                        capture_output=True, text=True).stdout
total = 0
owners = collections.Counter()
threads = collections.Counter()
leaves = collections.Counter()
for sample in script.split("\n\n"):
    lines = sample.strip().splitlines()
    if len(lines) < 2:
        continue
    head = re.findall(r"\d+", lines[0])
    if len(head) < 2:
        continue
    period = int(head[1])
    frames = [line.split(None, 1)[1].strip() for line in lines[1:] if len(line.split(None, 1)) > 1]
    kind = next((name for key, name in KERNEL if any(f"_{key}" in frame or frame.startswith(key)
                 for frame in frames[:30])), "user")
    owner = next((frame for frame in frames if frame.startswith(OWNERS) or
                  any(f".{key}" in frame for key in OWNERS)), "other")
    total += period
    owners[f"{owner[-70:]} [{kind}]"] += period
    threads[head[0]] += period
    leaves[f"{frames[0][:60]} [{kind}]" if frames else "none"] += period
for name, counter, limit in (("owner", owners, 40), ("thread", threads, 14), ("leaf", leaves, 30)):
    for key, period in counter.most_common(limit):
        print(f"{name} {100 * period / max(total, 1):5.1f}% {key}")
