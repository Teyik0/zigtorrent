# DHT routing cache

The standalone native DHT service has an explicit persistent mode:

```sh
zig-out/bin/zigtorrent dht-serve-cache 127.0.0.1:6900 ./dht-cache 30000 127.0.0.1:6901
zig-out/bin/zigtorrent dht-serve-cache 127.0.0.1:6900 ./dht-cache 30000
```

The first command may use a literal bootstrap. The second uses the saved hints.
The original `dht-serve` command keeps its existing arguments and does not access
a cache. This CLI mode does not itself enable an Engine listener or modify Tofu.
The [native Engine API](native-dht-listener.md) separately exposes optional
listening/persistence through the same core.

The directory is created with mode0700, its parent must already exist, and an
existing directory must exclude group/other access. Paths are bounded to4095bytes.
A retained advisory lock excludes another cooperating process. The operating
system releases the lock on process exit, including a forced termination; the
remaining lock file does not itself indicate a live owner. This implementation
is limited to macOS/Linux; Linux runtime verification is separately reported.

## Trust and replay

`routing.bin` contains the local node ID and at most1288compact contacts for one
address family. ZDR1 has a64-byte header followed by26-byte IPv4 or38-byte IPv6
records, at most49008bytes. Its SHA256 covers the header excluding the digest and
all records. This detects corruption, not intentional modification by someone
who can rewrite the private directory.

Decoding rejects invalid lengths, versions, flags, reserved fields, checksums,
addresses, public BEP42 identities, duplicate IDs/endpoints and our own saved ID.
An invalid existing cache causes an explicit startup error before UDP readiness;
it is not silently replaced. Cache/lock symlinks and non-regular or multiply
linked files are refused. Same-user noncooperating directory mutation remains
outside the advisory-lock guarantee.

The local ID is reused through BEP42 derivation for the actual bind address.
Changing that address can change its prefix. Fresh random secrets are generated
at each start. Tokens, secrets, failure counters and timestamps are never saved.
Every loaded endpoint must answer a new correlated ping before admission. Its
saved remote ID is a hint: a legitimate restarted endpoint may answer with a
new valid ID. Loaded records are never inserted directly as GOOD routes.

A cursor feeds the existing64candidate slots and at most three active queries.
Saturation pauses replay rather than growing memory or dropping the remaining
records. Until the initial replay and its queued lookups drain, checkpoints are
withheld. A short clean run retains the previous file and reports
`dht cache: replay pending, previous snapshot retained`; it does not discard an
unprobed tail of hints. It does not guarantee that every cached endpoint can be probed before
the caller's overall service deadline. Remote timeouts use the usual two1000ms
attempts. Only currently GOOD contacts are included in a new snapshot; an offline
old contact can consequently disappear from a later cache.

## Checkpoints and failures

A checkpoint is attempted every5000ms while the service runs. One immutable
output buffer and one I/O job are allowed at a time. A busy job postpones the next
snapshot. The actor prepares the bounded snapshot, and the worker writes and
synchronizes it without making the UDP actor wait for disk synchronization.
Clean deadline completion joins the pending job and synchronizes a final snapshot
when initial replay is complete. Otherwise it explicitly reports the retained
previous snapshot. Forced termination can lose changes since the last
completed checkpoint, including an initial ID if no checkpoint completed yet.

The cache directory reserves `routing.bin`, `lock` and `routing.pending`. A single
fixed staging file is written, synchronized, atomically renamed within the
same directory, then the directory is synchronized. An interrupted staging file
is never promoted or treated as routing input; the next owner checks its type,
link count, bounded length and ZDR1 prefix before reusing it. Unknown malformed
staging content is refused and preserved. Only this reserved staging name is
reused; unrelated directory entries are not removed. Repeated interruptions cannot
create a new random name each time. Legacy random temporary names produced by
older builds are not automatically removed. Before rename, a write,
file-sync or rename failure leaves the old snapshot. After rename, directory-sync
failure leaves a complete new file but its crash durability is uncertain. Errors
surface through the server rather than being reported as a saved checkpoint.
Cleanup joins outstanding I/O before closing handles. There is no guarantee of
a final save after cancellation or another fatal server error.

## Verification

The current full Debug graph passes1357/1358tests with one explicit macOS
cross-IP skip; Safe unit coverage is998/998. SDK unit checks pass129Bun+6Node.
Seven independent process scenarios cover restart, lock contention, corruption,
changed remote identity, forced termination after checkpoint and incomplete replay.
Three additional store cases cover partial staging, malformed staging and unsafe
filesystem entries;32simulated restarts exercise the fixed staging namespace.
Codec fuzz adds10056explicit-seed0runs to the earlier retained corpus.
A Linux x86_64-musl CLI cross-build succeeds; it was not executed on Linux.
Exact logs, artifact hashes and the earlier results they supersede are in
[progress](progress.md). The cache is an optional98072-byte startup allocation on macOS ARM64, separate
from the unchanged173040-byte service Workspace. It adds one worker job in the
existing fixed task pool; worker stacks, kernel memory and RSS are separate.
Its native size is exposed by `zig build audit-io`
and [the fixed-budget audit](io-runtime-audit.json). Neither the cache checksum
nor these tests establish complete BEP5 compliance, public-network convergence,
whole-process allocation control or performance superiority.
