# Zstd legacy mutation differential, 2026-12-08

The mutation differential samples single-byte flips, two-byte flips and
truncations of the 35 legacy fixtures and compares five paths against the
one-shot legacy decoder: the source-backed stream decoder, the chunk facades
with a finite `max_frames` (their preflight walks the legacy block headers),
and the incremental decoder in its direct-history, caller-history-workspace
and stable-output modes with random input/output chunk sizes. A frame the
oracle accepts and consumes completely must decode to the same bytes through
every path; a frame it rejects must not be accepted as a complete frame.
Frames compressed with a v0.5, v0.6 or v0.7 dictionary run the same comparison
with that dictionary attached. For the v0.7 frame, a second pass mutates only
bytes after the header, so the dictionary ID stays intact, and compares the
one-shot options, source, chunk and incremental `dictionary_set` routes
against the same oracle. The caller-history mode uses a finite 1 MiB window
cap, so a mutation that declares a larger window is outside that mode's
scope; the other four paths still compare it.

The first run found a real difference on a v0.5 frame whose window descriptor
was flipped from 4096 to 2048. The one-shot decoder still accepted a match
distance above 2048 because it never checked the declared window, while the
source decoder correctly rejected it. The one-shot decoder now applies the
same rule as the source history: once the frame output reaches the declared
window, a match may not reach farther back; before that, dictionary content
is additional history and the existing dictionary bound applies. The
streaming path keeps enforcing the window through its history source, and a
frame of 0.1 to 0.3 declares no window.

Extending the differential found the same leniency in two more incremental
paths. The direct-history path bounded the stored history to the window but
added the current block's output without the window cap, so a 4096-byte v0.5
block with a 2048-byte window still accepted a distance above 2048. The
stable-output path used the window-bounded history backend but copied the
block-local part of a match without the same cap. Both paths now compute the
visible history exactly like the history workspace: before the frame reaches
the window, the dictionary and all frame output are visible; afterward only
the newest window bytes are.

The same run also found a safety defect in `legacy.framePrefixInfo`: it
sliced the frame to the header size before checking that the header was
present, so a v0.7 header cut before its declared length panicked instead of
returning `TruncatedFrame`. The parser now checks the length first, and a
public test cuts the v0.7 header at every position between the magic number
and the complete header.

Validation: all 37 `Zstd legacy` tests pass, including the five-path mutation
differential, and `check-zstd-source-reverse -Doptimize=ReleaseSafe` passes
17/17 steps, 180/180 native and x86 tests and 90/90 tests executed in WASI.
The full gate on the cumulative tree passes: **426/426 steps, 6230/6232 tests
(2 skipped), exit 0**. This increment makes no wire or performance claim;
frames that both decoders already accepted are unchanged.
