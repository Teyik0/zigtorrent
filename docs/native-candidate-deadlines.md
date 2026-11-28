# Candidate deadlines and transport fallback

## Correction on2026-11-09

A peer that reveals another candidate through PEX must not regain a fresh
candidate reservation merely because its TCP attempt changes to uTP.
`Connection.configure_alternate_budget` preserves the earlier absolute peer
ceiling when recomputing the remaining allowance. `open_live` uses the same
clamp rather than duplicating it. Global deadlines and configured timeouts are
unchanged. Cancellation, identity, authentication and storage errors retain
their existing final/retry classification.

An active transfer can learn its first candidate reservation after its
Connection was created. `finish_transfer` now carries that newly introduced
ceiling back to Connection before retry. It preserves an existing full ceiling
when the transfer only held its first-transport sub-budget. Useful data or a
local rate wait still releases the initial ceiling as before. No new runtime
allocation, field, socket, dependency or public capability is introduced.

## Evidence and limits

The original1057-source SDK graph remains FAILED:149/183 successful steps, one
failed and33 blocked. Its Bun imported v2 reverse dynamic-PEX case timed out
at32768/72770 verified bytes. Complete source/binary/log/fixture readback is
`verification/ip-filter-channel-20261109/family-global-evidence.json`. Five
unchanged-addon replays pass20 cases. Those replays do not resolve the original
intermittent failure or establish a historical root cause. An initial diagnostic
path-loading mistake is retained separately as a setup failure, not a network
reproduction.

Two deterministic native regressions expose the reservation rearming and lost
cleanup propagation independently. Frozen red and partial-red inputs/results
are retained separately. Corrected native filters pass22/22:12 named budget/
transport behaviors and10 import sentinels, naturally9.67s. Existing useful-data,
unlimited-idle, cancellation and real transport fallback checks remain in the
selected set. The SDK build passes; the original unchanged network scenario
passes4 Bun and4 Node exact cases with the corrected b42365b9 addon, preserving
the2500ms native deadline. Source hashes remain unchanged per run.

Evidence directory: `verification/family-candidate-budget-20261109/`. The
corrected frozen1057-source candidate excludes the later shared RTC build target
and mutable worker deltas. Required default build/full native and complete SDK
gates for this correction remain pending. Installed package, final128-cycle
reconnection stress, production Tofu and native performance comparisons are
not qualified by these targeted results.
