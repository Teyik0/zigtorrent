#!/usr/bin/env python3
import collections
import json
import statistics
import sys


def cell(values):
    return f"{statistics.median(values):.2f} ({max(values):.2f})"


rows = collections.defaultdict(list)
for line in open(sys.argv[1]):
    row = json.loads(line)
    if "round" in row:
        rows[row["version"], row["delay_s"], row["pair"]].append(row)
print("| Format | Start | Pair | Rounds | Seed copies | End, s | Client | From seed | From other "
      "| Twice |")
print("|---|---|---|---|---|---|---|---|---|---|")
for (version, delay_s, pair), group in sorted(rows.items()):
    good = [row for row in group if not row["failed"]]
    if not good:
        print(f"| {version} | {delay_s} | {pair} | 0/{len(group)} |")
        continue
    head = (f"| {version} | {delay_s:.0f} s | {pair} | {len(good)}/{len(group)} "
            f"| {cell([row['seed_copies'] for row in good])} "
            f"| {cell([row['last_s'] for row in good])} ")
    for name in dict.fromkeys(pair.split("+")):
        clients = [client for row in good for client in row["clients"] if client["name"] == name]
        print(head + f"| {name} " + " ".join(
            f"| {cell([client[key] for client in clients])}"
            for key in ("from_seed", "from_other", "twice")) + " |")
