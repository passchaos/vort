# Zstd decoder: sequence executor and literal/match copy hot-path slice, 2026-12-18

Decision: **ACCEPTED as an incremental slice**. On a 144-row
reference-normalized paired whole-frame matrix the candidate improves
**1.05729x** geomean over the decoder baseline, lifts candidate/libzstd
1.6.0 geomean from 0.91440x to 0.96679x, and brings 30 of 144 rows to or
above the pinned libzstd 1.6.0 throughput. Wire bytes, error contracts,
streaming state retention, and output limits are unchanged.

Base: main `9dedccd` (FSE table/parser and Huffman/raw hot-path slice).
Candidate commits on top of main:

- `06e1791` `perf(zstd): streamline sequence executors and literal copies`
- `f7607d6` `perf(zstd): tighten raw offsets and match wildcopy loops`
- `fb15c67` `perf(zstd): skip empty literal copies in generic all-FSE loop`

Tested candidate binary
`/home/passchaos/project-z/vort-zstd-binaries-20261218/candidate5`
(SHA256 `c3f5f27b83ab41f2b3789b73ac047d4d8461a33b701afe763e3c28f34f72bb99`);
baseline binary
`/home/passchaos/project-z/vort-zstd-binaries-20261218/baseline-head`
(SHA256 `2aa733e83c64abe8ca629f7ea5ba70f6f3bb55591bebb77471c9b851d2cbba2d`);
reference libzstd 1.6.0 default-ASM
`/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0`
(SHA256 `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`).

## Whole-frame matrix

Frozen Silesia fixtures
(`/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216`),
144 rows (12 corpora x 3 sizes x 2 levels x cold/prepared), 4 children
per row in `BCCB` order (2 baseline, 2 candidate; 576 child reports),
6 paired rounds per child after 2 warmup iterations (iterations: 100 for
64 KiB, 12 for 1 MiB, 1 for full). Each child report keeps the median of
`reference_ns / vort_ns`; the row metric is the ratio of the median
candidate child to the median baseline child, so host frequency drift
cancels through the co-timed reference. Children must satisfy
CPU-time/wall-time >= 0.95, pair max/min <= 1.45, and SMT sibling busy
<= 0.08; 53 of 576 children needed one or more retries (max 38), and all
576 retained children qualified (min CPU ratio 0.96, max pair ratio
1.428, max sibling busy 0.08). CPU: Intel Core i7-10700K @ 3.80 GHz
pinned to CPU 3 (SMT sibling CPU 11); Zig 0.16.0 `ReleaseFast`, target
CPU `skylake+pku+sgx`, one thread. Unrelated background jobs were active
on the host during collection.

| Metric | Value |
| --- | ---: |
| Rows | 144 |
| Reference-normalized candidate / baseline geomean | **1.05729x** (+5.73%) |
| Worst row | 0.8741x (`reymont.1048576.3.prepared`; CPU13 recheck 1.0695x) |
| Best row | 1.2467x (`nci.65536.3.prepared`) |
| Rows below 0.98x | 4 (all positive on CPU13 recheck) |
| Rows below 0.99x | 5 |
| Candidate / libzstd geomean | 0.96679x (baseline 0.91440x) |
| Rows at or above libzstd 1.6.0 | 30 of 144 |

Per-corpus geomean (candidate / baseline): x-ray 1.0925x, osdb 1.0807x,
ooffice 1.0682x, dickens 1.0681x, sao 1.0660x, mr 1.0557x, nci 1.0515x,
mozilla 1.0484x, samba 1.0477x, xml 1.0385x, webster 1.0362x, reymont
1.0355x.

The four rows below 0.98x were rechecked on CPU 13 with the same child
layout and iteration counts (`raw/quick-screen-recheck/`):

| Row | Full matrix | CPU13 recheck |
| --- | ---: | ---: |
| `reymont.1048576.3.prepared` | 0.8741x | 1.0695x |
| `mr.1048576.19.prepared` | 0.8851x | 1.0623x |
| `webster.1048576.19.prepared` | 0.9153x | 1.0492x |
| `xml.65536.3.prepared` | 0.9435x | 1.0962x |

The same CPU13 pass measured the paired cold controls at 1.0631x
(reymont), 1.0617x (mr), 0.8957x (webster, which was 1.0578x in the main
matrix), and 1.0757x (xml), confirming residual host-contention noise
rather than a systematic regression on those rows.

Key rows (candidate / baseline norm and candidate / libzstd):

| Row | Norm | Candidate / libzstd |
| --- | ---: | ---: |
| `x-ray.1048576.19.cold` | 1.1181x | 0.9362x |
| `x-ray.1048576.19.prepared` | 1.1275x | 0.9453x |
| `x-ray.full.19.cold` | 1.1285x | 0.9352x |
| `x-ray.full.19.prepared` | 1.1294x | 0.9645x |
| `mozilla.1048576.19.cold` | 1.0585x | 0.8276x |
| `mozilla.1048576.19.prepared` | 1.0630x | 0.8290x |
| `sao.full.3.cold` | 1.0836x | 0.9170x |
| `sao.full.3.prepared` | 1.0815x | 0.9141x |
| `nci.65536.19.prepared` | 1.0846x | 1.0658x |
| `dickens.1048576.3.prepared` | 1.0719x | 0.9882x |
| `samba.full.19.cold` | 1.0466x | 0.8686x |
| `xml.full.19.cold` | 1.0308x | 0.8905x |

## Changes

1. **Raw all-FSE executor** (`src/zstd.zig`):
   - `allow_wildcopy` becomes comptime so the wildcopy and exact paths
     are specialized; output cursor, reader, remaining count, FSE states,
     and repeated offsets are localized with one deferred `written` store.
   - The grouped-field fast path is a direct
     `total_bits <= 56 and reader.remaining_bits >= 64` predicate using
     `ShiftingGroup.initProven`, removing the per-field optional chain.
   - Literal bounds collapse to one comparison against the maintained
     `literal_offset <= literals.len` invariant; wildcopy capacity uses
     `output_limit = output.len -| 15` and `output_after_literals`.
   - Literal runs of 16 or more bytes use `appendBulkExact16`; the final
     sequence is split into `executeRawLastSequence` so the hot loop no
     longer carries last-sequence branches or state publication.
2. **Generic all-FSE Huffman executor** (`src/zstd.zig`): localized
   output cursor, states, reader, and remaining count; direct
   `ShiftingGroup` predicate; `output_limit`; empty literal copies are
   skipped when `literal_len == 0`.
3. **Split executors** (`src/zstd.zig`):
   - Medium split: local repeated offsets, `output_limit` /
     `output_after_literals` capacity checks, simplified literal bounds,
     and an exact `appendNonOverlapping16To31/32To63` branch for
     non-overlapping 17-63-byte matches.
   - Dense split: local repeated offsets, `output_limit`, simplified
     literal bounds.
   - Wide split: entry-field loads when `use_wide_copies`, local repeated
     offsets, `output_limit` / `output_after_literals`, and an inline
     non-overlapping short-offset path (`match_offset < 16`,
     `match_offset >= match_len`, `match_len <= 16`) using
     `appendShortNonOverlapping`.
4. **Literal copy** (`src/zstd/literals/copy.zig`): new
   `appendBulkExact16` copies 16+ byte literal runs with a 32-byte vector
   loop, an optional 16-byte chunk, and an overlapping 16-byte tail, so
   the source (the compressed block) is never over-read.
5. **Match copy** (`src/zstd/sequence/match_copy.zig`): new
   `appendShortNonOverlapping` handles 3-16-byte non-overlapping matches
   with exact source bounds; `appendForwardWildcopy16` uses a
   source/destination/remaining loop instead of offset arithmetic.
6. **Routing** (`src/zstd/sequence/decode_policy.zig`): `split_literal_min`
   lowers from 16 KiB to 4 KiB (with `generic_split_literal_min` aliasing
   it) so literal-dense Huffman blocks share the 4 KiB split threshold;
   compressed-block routing also selects the split executor for
   `preferHuffmanAllFse` sequence counts.

## Rejected experiments

All reverted before the final commits; kept here to avoid retrying.

| Variant | Result |
| --- | --- |
| Raw executor local output/states array with deferred store | LLVM byte-split/vpshufb blowup, about +13% instructions |
| Raw entry-form table loads | Regressed focused rows; entry form kept only for wide split |
| Scalar local repeated offsets in raw / all-FSE Huffman | Regressed; local `[3]usize` array works in raw only with the last-sequence helper |
| `noalias` parameters | No instruction change |
| Persistent bit `Window` | About +1.5% instructions |
| Match-offset bounds via wrapping `match_offset -% 16 < available -| 15` | Regressed |
| Dense `output_after_literals` reuse, frame cursor, zero-literal branch, exact 16-31 match | Regressed unrelated hot-loop codegen |
| Wide field-load deferral | Regressed |
| Wide / dense exact 17-63-byte match branches | Hurt x-ray/sao (wide) and dickens (dense); kept only for medium split |
| `appendBulkExact16` countdown or source/dest/remaining rewrite | Regressed |
| `appendBulkWildcopy16` loop rewrite | Regressed x-ray/mozilla/dickens |
| Packed 64-bit FSE entry stores | Regressed mozilla/sao |
| Outlined `copyColdFrameMatch` helper | Shifted NCI medium hot codegen; branch misses rose from 443K to 1.4M |
| `.p2align` on dense/medium/raw loops | NCI branch misses rose from 233K to 892K |
| Higher Huffman wildcopy block threshold | No effect |

## Verification

- `zig fmt --check src/zstd.zig src/zstd/literals/copy.zig
  src/zstd/sequence/decode_policy.zig src/zstd/sequence/match_copy.zig`
  and `git diff --check`: passed.
- 18 focused Zstd test filters covering bulk literal copy, short
  non-overlapping match copy, split/dense selection, split all-FSE
  oracle, large raw-literal all-FSE streaming, FSE raw sequence loops,
  raw-mixed oracle, Generic bulk, in-place and reusable decode limits,
  dense transition/match-copy kernels, bounded forward wildcopy,
  compact split wildcopy, and deferred split arbitration: exit 0 for
  every filter (`raw/focused-zstd-tests.log`).
- Whole-build verification passed (`raw/gate.log`, `raw/gate-exit.txt`):
  `taskset -c 1-6,9-14 zig build -j12 test check check-wasm -Doptimize=ReleaseSafe --summary all`
  exited 0 with `Build Summary: 573/573 steps succeeded; 6550/6552 tests
  passed (2 skipped)`. Zig emitted `failed command:` diagnostics for
  successful steps that wrote stderr (including the WASI node gate); the
  process exit code was 0 and the final Build Summary is green.

## Raw artifacts

`raw/summary.json` (144-row normalized matrix summary), `raw/fullscreen.log`
(matrix log), `raw/full_screen.py` (matrix driver), `raw/quick_screen.py`
and `raw/quick-screen-recheck/` (CPU13 rechecks of the four weak rows and
their cold controls), `raw/binaries.sha256` (baseline, candidate, and
reference hashes), `raw/gate.log` and `raw/gate-exit.txt` (full gate output
and exit code), `raw/focused-zstd-tests.log` (focused Zstd test filters).
