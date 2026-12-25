# Slack owned history: attempted structural fix, not landed

This records an unfinished 2026-12-25 attempt to remove the duplicate block
preflight measured at about 26% of the Dickens 1 MiB push loop. It is **not in
production**; the tree was restored to the validated `486a141b` source
(`src/zstd.zig` SHA `9a9a3789…`).

## Why the slack layout is the right target

The reference keeps `min(contentSize, windowSize + 2*blockSize + 2*WILDCOPY)` of
retained output (`lib/decompress/zstd_decompress.c:1969-1984`) and always
regenerates a block into free space after the live window, then flushes
(`:2056-2080`). Vort instead keeps an exact-W ring, so a regenerated block lands
on the oldest live bytes. Before it may do so it must already know the exact
regenerated size *and* the deepest earlier byte the block references, which is
why `parsedCompressedBlockDecodedSize` reads the sequence stream and validates
Huffman termination and then the executor reads the same block again.

## What the attempt changed

- `src/zstd/incremental/owned_history.zig`: replaced ring append with a linear
  live suffix (`items[oldest..]`), added `compact` and `publish`, and made the
  match copy operate on a contiguous window.
- `src/zstd.zig`: write position became the end of live history, admission
  became `len <= capacity - items.len` (free space after the live window), the
  generation view became `allocatedSlice()[oldest..items.len+len]` with the live
  window as contiguous prefix, the external-prefix `earlier` span was deleted,
  and `direct_history_slack` kept capacity at or below `2 * window`.

With that layout a speculative block never touches live history, so a declined
or failed generation needs no rollback, and the preflight stops being required
for admission.

## Measured status before reverting

| Suite | Result |
|---|---|
| `Zstd window` (unit and fixture contracts) | 20/20 |
| `zstd default block stream` | 37/37 |
| `incremental` | 263/268 |

Two fixture assertions had to change, both because the old behaviour was a
consequence of the ring rather than a contract worth keeping:

- `window_sequences_stream_tests.zig` asserted `direct_history_start == written % 4096`;
  it was replaced by the stronger, layout-independent invariant that the live
  suffix equals the newest `min(written, 4096)` produced bytes.
- `external_prefix_stream_tests.zig` asserted that block 7 must be **refused**
  because it would overlap the old external span by one byte. With retained
  slack the block is admitted and no external span is needed.

## The unresolved failures

A second, more careful attempt gated the slack on
`options.max_working_memory == maxInt(usize)`, so callers that pin an exact
budget keep the minimal layout. That removed none of the blocking failures; the
`incremental` suite then reported **seven**:

- `zstd.test.Zstd incremental decoder streams legacy frames`
- `zstd.incremental.fuzz_driver … honors every deterministic seed without leaks`
- `zstd.incremental.fuzz_driver … broad deterministic seed sweep`
- `zstd.incremental.limits_tests … persistent allocation budget exact below reset and reconfigure`
  (fails at `limits_tests.zig:314`, `expect(produced != 0)`: with a larger
  up-front reservation the `max_working_memory = peak - 1` case is rejected
  before any prefix is published, instead of part way through)
- `zstd.incremental.compressed_workspace_tests … preserves history quota accounting`
- `Zstd history workspace max window rejects complete headers before payload`
- `Zstd history workspace can be changed while waiting for a dictionary`

None of these is diagnosed to a root cause except the limits test above. They
are **not** known to be test-expectation churn; several plausibly indicate
defects in the new append/publish arithmetic. The design must not be assumed
correct because the window and block-stream suites pass.

## What the follow-up needs

1. Diagnose each failure above individually against the new append/publish
   arithmetic; treat the legacy, fuzz and workspace failures as possible defects
   rather than expectation churn.
2. Decide the memory contract explicitly: either publish the retained suffix as
   a separate reported scope, or accept and document that a pinned
   `max_working_memory` changes *when* the budget is exceeded.
3. Route the bound-history and legacy-frame paths through their own bindings
   instead of relying on an early return in the reservation.
4. Re-run the 16-row current-source screen against the frozen `958a7be7` image,
   plus the cross-ISA window contract, before any claim.

This line was abandoned for the session after two attempts because each
iteration destabilised a different cluster of pinned invariants; the source was
restored to the validated `486a141b` tree each time (`src/zstd.zig` SHA
`9a9a3789…`, `incremental` 270/270).

Expected ceiling if it lands: removing the duplicate preflight is worth up to
about 1.35x on the profiled lifecycle, and it also removes most
`writeBlockSequences` fallback. It would still not reach libzstd parity, because
the fused sequence/copy loop remains roughly 2.7x heavier per output byte.
