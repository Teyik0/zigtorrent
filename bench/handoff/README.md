# Handoff timing from completed download to active seeding

`seed_after_download` keeps the engine slot, catalogue, verified storage and
counters; it reopens a new seed listener and announces it. This runner times
that transition once per trial after the transfer completes, from the observed
completed phase until the first snapshot reporting the seed listener live.

```sh
zig build -Doptimize=ReleaseFast --prefix /tmp/zigtorrent-bench-release
bun bench/handoff/run.ts /tmp/zigtorrent-bench-release/bin/zigtorrent \
    bench/handoff/results-handoff-macos-arm64.json \
    [SIZE_MIB=256 PIECE_KIB=256]
```

## Results, 256 MiB, piece 256 KiB, macOS arm64, 1 November 2026

Medians of five rounds; `bench/handoff/results-handoff-macos-arm64.json` holds
every sample. Wall time covers engine start through the observed `seeding`
snapshot, so the handoff column is `seeding − completed` per round.

| Metric | Value |
| --- | ---: |
| Start → completed phase (median) | 3.72 s |
| Start → seeding listener (median) | 3.72 s |
| Median handoff gap (completed → seed listener) | 0.29 ms |
| Handoff gap range | 0.25–2.87 ms |

## Limits

Same machine, warm cache, loopback, one engine instance per round (the Bun SDK
factory does not support reopening a handle after its engine closed during this
measurement). The measured transition is one cold handoff on macOS aarch64; it
is not an engine lifetime, restart or tracker-announce latency claim. The seed
listener is observed through bounded snapshot polling, not an event callback.
