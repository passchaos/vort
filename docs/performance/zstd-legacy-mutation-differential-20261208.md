# Zstd legacy mutation differential, 2026-12-08

The new mutation differential samples single-byte flips, two-byte flips and
truncations of the 35 legacy fixtures and compares four paths against the
one-shot legacy decoder: the source-backed stream decoder, the chunk facades
with a finite `max_frames` (their preflight walks the legacy block headers)
and the incremental decoder with random input/output chunk sizes. A frame the
oracle accepts and consumes completely must decode to the same bytes through
every path; a frame it rejects must not be accepted as a complete frame.
Frames compressed with a v0.5, v0.6 or v0.7 dictionary run the same comparison
with that dictionary attached.

The first run found a real difference on a v0.5 frame whose window descriptor
was flipped from 4096 to 2048. The one-shot decoder still accepted a match
distance above 2048 because it never checked the declared window, while the
source decoder correctly rejected it. The one-shot decoder now applies the
same rule as the source history: once the frame output reaches the declared
window, a match may not reach farther back; before that, dictionary content
is additional history and the existing dictionary bound applies. The
streaming path keeps enforcing the window through its history source, and a
frame of 0.1 to 0.3 declares no window.

Extending the differential to the incremental decoder found the same class
of leniency there: the direct-history path bounded the stored history to the
window but added the current block's output without the window cap, so a
4096-byte v0.5 block with a 2048-byte window still accepted a distance above
2048. The direct-history path now computes the visible history exactly like
the history workspace: before the frame reaches the window, the dictionary
and all frame output are visible; afterward only the newest window bytes are.

Validation: all 37 `Zstd legacy` tests pass, including the expanded mutation
differential, and `check-zstd-source-reverse -Doptimize=ReleaseSafe` passes
17/17 steps, 180/180 native and x86 tests and 90/90 tests executed in WASI.
The full gate on the parent tree was 426/426 steps and 6229/6231 tests
(2 skipped). This increment makes no wire or performance claim; frames that
both decoders already accepted are unchanged.
