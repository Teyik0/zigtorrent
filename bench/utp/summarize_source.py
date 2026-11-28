import argparse
import csv
import json
from pathlib import Path
import statistics

parser = argparse.ArgumentParser()
parser.add_argument("trials", type=Path)
args = parser.parse_args()
inputs = json.loads((args.trials / "inputs.json").read_text())
if inputs.get("unchanged") is not True:
    raise ValueError("Source benchmark inputs changed")
runs = json.loads((args.trials / "runs.json").read_text())
def mib(value):
    return None if value is None else value / 1048576


metrics = {
    "source_cpu_s": lambda r: r["source_usage"]["user_s"] + r["source_usage"]["system_s"],
    "source_rss_mib": lambda r: r["source_usage"]["rss_bytes"] / 1048576,
    "source_footprint_mib": lambda r: mib(r["source_usage"]["peak_footprint_bytes"]),
    "source_instructions": lambda r: r["source_usage"]["instructions_retired"],
    "source_cycles": lambda r: r["source_usage"]["cycles_elapsed"],
    "receiver_wall_s": lambda r: r["elapsed_s"],
    "source_span_s": lambda r: r["source_elapsed_s"],
    "source_data": lambda r: r["relay"]["source_data"] if r["relay"] else None,
    "source_state": lambda r: r["relay"]["source_state"] if r["relay"] else None,
    "wire_datagrams": lambda r: r["relay"]["received"] if r["relay"] else None,
    "wire_bytes": lambda r: (
        r["relay"]["source_bytes"] + r["relay"]["receiver_bytes"] if r["relay"] else None
    ),
}
groups = {}
excluded = []
common_receiver = None
for run in runs:
    if run["exit_code"] or not run["qualified"]:
        excluded.append(run)
        continue
    data = json.loads((args.trials / (run["label"] + ".json")).read_text())
    if not data["measure_seed"] or len(data["records"]) != 1:
        raise ValueError("Expected one native sender observation")
    for key in ["binary", "reference", "seed_binary"]:
        if inputs["inputs"].get(data[key]) != data[key + "_sha256"]:
            raise ValueError("Native source trial fingerprint mismatch")
    record = data["records"][0]
    if record["transport"] != "lt-utp" or record["source_usage"] is None:
        raise ValueError("Expected common native libtorrent receiver and measured sender")
    if record["source_exit_code"] not in [0, 130]:
        raise ValueError("Unexpected sender termination")
    if record["source_exit_code"] == 130 and not record["source_stop_requested"]:
        raise ValueError("Sender interruption was not requested")
    receiver = {"sha256": data["reference_sha256"], "version": record["version"]}
    if common_receiver is not None and receiver != common_receiver:
        raise ValueError("Source observations do not share the same native receiver")
    common_receiver = receiver
    if run["outer_warmup"]:
        continue
    groups.setdefault(run["profile"], {}).setdefault(run["engine"], []).append(record)
summary = {}
rows = []
for profile, engines in groups.items():
    for engine, records in engines.items():
        result = {}
        for metric, extract in metrics.items():
            samples = [value for record in records if (value := extract(record)) is not None]
            if not samples:
                continue
            result[metric] = {
                "median": statistics.median(samples), "min": min(samples),
                "max": max(samples), "n": len(samples),
            }
            rows.append([profile, engine, metric, *result[metric].values()])
        summary.setdefault(profile, {})[engine] = result
report = {
    "qualified": summary, "excluded": excluded, "trials": len(runs),
    "common_receiver": common_receiver,
}
(args.trials / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
with (args.trials / "summary.csv").open("w") as stream:
    writer = csv.writer(stream)
    writer.writerow(["profile", "engine", "metric", "median", "min", "max", "n"])
    writer.writerows(rows)
print(json.dumps({"profiles": list(summary), "excluded": len(excluded), "trials": len(runs)}))
