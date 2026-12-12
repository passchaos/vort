# libzstd 1.6.0 Source comparison

The benchmark library and the local source checkout are pinned to
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`. The benchmark times the
same input and output callback adapter on both paths. The reference
resets its retained DStream with `ZSTD_reset_session_only`, feeds its
input page, and publishes each returned output-page span to the sink.
[Benchmark lifecycle](../../../../tools/decode/zstd_source_sink_compare.zig#L163) · [Reference driver](../../../../tools/decode/zstd_source_sink_reference.zig#L65)

## Where libzstd saves work

- **Whole input spans.** DStream borrows the next compressed span
  directly when it fits in the current input page, and fills its
  retained input buffer when the span crosses pages. Full-file
  `x-ray` L19 uses 79 source reads for 5,129,823 bytes in the reference
  and 2,824 reads for 5,130,019 bytes in Vort. Before collecting a whole
  block into scratch on the generic Source path, preserve the existing
  metadata-validation and source-fault order. A resident immutable view
  can use the contiguous decoder without introducing a new read.
  [libzstd input stages](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2272-L2318) · [Vort metadata cursor contract](../../../../src/zstd/source/forward_cursor.zig#L1)
- **Output storage as history.** libzstd decodes into its retained output
  buffer and refers to those bytes as prefix history. After draining,
  it wraps only when the remaining tail cannot hold the next block.
  At a discontinuity, the former buffer suffix becomes external
  history. Vort's ordinary callback path leases the staged plaintext
  directly to its sink and also writes it into a separate history
  ring for future matches.
  [libzstd output destination](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2056-L2075) · [Drain and wrap](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2320-L2335) · [External history mapping](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L2281-L2288) · [Vort block commit](../../../../src/zstd/source/compressed_block/execute.zig#L181)
- **Sequence loop with local state.** libzstd builds the tables before
  the block loop, holds the entropy state and output pointers locally,
  and joins literal and match copies under a common fast-path boundary.
  It selects a separate prefetching loop for sufficiently frequent long
  offsets or a cold dictionary. Vort can carry a validated resident
  loop over the existing table views, returning state at source or
  quota boundaries.
  [libzstd hot sequence loop](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1659-L1678) · [Copy limits](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1028-L1069) · [Long-offset choice](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L2235-L2274) · [Vort executor](../../../../src/zstd/source/compressed_block/execute.zig#L12)
- **Hash on demand.** libzstd enables content hashing only when it will
  validate the footer. The current Vort candidate follows that policy
  and additionally accepts the independent checksum demand from a seek
  table. Footer reads remain part of exact input consumption.
  [libzstd checksum flag](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L719-L720) · [Stream checksum update](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L1369) · [Vort seek decode](../../../../src/zstd/source/seek_decode.zig#L334)

## Single-pass shortcut in the reference

DStream can decode directly to the caller's output page when the first
input page contains the entire frame and known declared output fits.
The archived `upstream-census.py` checks the pinned library's
`ZSTD_findFrameCompressedSize`, `ZSTD_getFrameContentSize` and
`ZSTD_DStreamOutSize` against every measured condition. This covers
24 of the 72 cases with 64 KiB read and write limits. None of the 12 measured 4 KiB cases satisfies both buffer limits.
[Single-pass condition](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2184-L2200)

## Next measured changes

The archived `upstream-last-block.py` decodes every frozen wire through
the pinned reference block API and checks its exact input boundary and
plaintext digest. Terminal blocks account for 100% of the plaintext
in the 64 KiB group, 9.48% at 1 MiB and 0.42% in the full-file group.
These fractions describe potential history-copy traffic, with
throughput left to the next paired measurement.

The retained history capacities from the accepted benchmark
can hold the complete frame in all 24 small cases, all 24 cases at
1 MiB and 4 of the 24 full-file cases. Those four account for 5.99%
of the full-file plaintext. The archived `upstream-arena-coverage.py`
matches these byte counts to the census of declared frame sizes.

1. Retire the last block's history write on the Source sink path. The
   sink holds the staged slice through short writes and publication
   retries. The next frame starts a fresh history binding. Retain the
   private frame executor's history behavior for callers that use it.
2. Compare direct decode into retained contiguous output for an
   admitted, dictionary-free frame that fits its arena. Reserve the
   tentative block beyond the committed prefix, publish that slice after
   success, and keep it through sink retries. Use a single explicit
   arena with proven ranges and preserve quota and checksum order.
3. For general wrapping, size the reservation for a complete next
   block disjoint from all previous visible history. A circular layout
   that abandons a short tail can need window plus two blocks ahead of
   any wide-copy padding. Test ring fallback and contiguous modes under
   the same bounds and keep their measured memory footprints.
   [libzstd retained buffer sizing](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L1969-L1984)

## Replay the counts

Use the extracted archive directory from the performance report and
the live frozen fixture manifest.

```sh
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_replay_dir/upstream-census.py" "$vort_frozen_manifest" |
  cmp - "$vort_replay_dir/upstream/stream-shortcut.json"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_replay_dir/upstream-last-block.py" "$vort_frozen_manifest" |
  cmp - "$vort_replay_dir/upstream/last-block.json"
python3 "$vort_replay_dir/upstream-arena-coverage.py" "$vort_replay_dir" |
  cmp - "$vort_replay_dir/upstream/arena-coverage.json"
```
