# Downloads from several peers, against btorrent and libtorrent

This bench downloads 384 MiB from 1 or 4 local peers with zigtorrent, btorrent and
libtorrent, over TCP or uTP, with or without added latency. It reports the median time, CPU
seconds and peak memory of each client. Clients alternate and the first one changes every
round. Every downloaded file is compared with the source; a wrong file or an error counts as
a failure and is left out of the medians.

It needs macOS or Linux, Python 3, Zig, Bun, a C++ compiler, `pkg-config`, libtorrent 2 and
Boost. `build` downloads the Blood compiler and the btorrent sources at a pinned commit.
Everything is written to the `--work` folder. Allow 3 GB.

```sh
python3 bench/peers/run.py --work /tmp/peers build
python3 bench/peers/run.py --work /tmp/peers run current btorrent libtorrent
```

To compare two versions, build each checkout under its own name:

```sh
python3 bench/peers/run.py --work /tmp/peers build --only-zigtorrent \
    --zigtorrent before=../main --zigtorrent after=.
python3 bench/peers/run.py --work /tmp/peers run \
    --case tcp:v2:4:1024:0 --rounds 21 before after btorrent
```

A case is `transport:version:peers:piece KiB:round trip ms`. Without `--case`, all 16 cases
run. Each result is one JSON line.

## Before trusting a time

- Run on mains power with nothing else busy. Each case waits up to 10 minutes for the load
  average to drop below `--load-max` (4 by default), then starts anyway.
- Write to a RAM disk with `--output`. Otherwise the disk decides the result.
- CPU and memory stay comparable on a busy machine; times do not.
- uTP times vary by up to 30 % between runs. Use 20 rounds or more before calling a gap.

## What serves the data

- Local TCP: `wire_seeder.c` sends prepared frames with `sendfile`, so the seeder is not the
  limit.
- uTP, or TCP with latency: a libtorrent seeder behind `utp_relay.cc` or `tcp_relay.ts`. The
  relays add delay only; neither one drops or reorders packets.

zigtorrent's time includes the final `fsync`. All clients connect in plaintext.
