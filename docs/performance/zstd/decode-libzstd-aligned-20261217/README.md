# Zstd decoder: libzstd-aligned setup and fast loops, 2026-12-17

Decision: **ACCEPTED**. The candidate is main commit
`1ed3e1b1ea1d2cfaf7eaf9631c067438ea9d8cb1` (rebased onto main
`7d1a607` from `b0fe349`; its code tree is identical to the benchmarked
integration commit `f0a8dc9`). It contains the earlier
decode-integration commits plus five libzstd-aligned improvements made
in this round:

- `290cb0b` match libzstd Huffman entry layout in fast loop
- `380a969` avoid zeroing and sort-building Huffman trees
- `800c963` spread FSE symbols in a branchless second pass
- `baf057f` avoid full sequence table and Huffman state copies
- `1ed3e1b` widen Huffman lookup range fills

## Whole-frame matrix

Paired single-core matrix on the 72 frozen Zstd fixtures
(`/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216`,
manifest SHA256 `9600fb0ae6861cd1e6d098a24084dabb83b0a70984a8a4577d160eea4685405d`),
144 rows (12 corpora x 3 sizes x 2 levels x cold/prepared), 2 visits,
`BC`/`CB` order, 6 paired rounds per report. CPU: Intel Core i7-10700K
@ 3.80 GHz, pinned to CPU 15; Zig 0.16.0 `ReleaseFast`, target CPU
`skylake+pku+sgx`; one thread. Reference: pinned libzstd 1.6.0
`/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0`.

Command:

```sh
python3 /tmp/vort-zstd-symbol-pipeline-20261217/matrix.py --full \
  /tmp/vort-zstd-final-20261217/base/bin/vort-decode-compare \
  /tmp/vort-zstd-final-20261217/candidate/bin/vort-decode-compare \
  /home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216/fixtures \
  /home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0 \
  /tmp/vort-zstd-final-20261217/full
```

| Metric | Value |
| --- | ---: |
| Rows | 144 |
| Candidate / baseline geomean throughput | **1.06034x** (+6.03%) |
| Worst row | 0.99626x (`webster.full.19.prepared`) |
| Best row | 1.24463x (`sao.1048576.3.cold`) |
| Rows below 0.98x | **0** |
| Candidate / libzstd geomean | 0.87591x (baseline 0.82834x) |

The candidate/libzstd column is the median of within-process paired
`reference_ns / vort_ns` ratios. Reference timing on small 64 KiB frames
showed process-level variation in earlier runs, so the candidate/baseline
paired throughput is the merge gate; the libzstd ratio is directional and
is reported with that caveat. The full 576-report raw sample set is in
`raw/runs.json.xz`; the derived per-row summary is `raw/summary.json`.

| Group | Candidate / baseline geomean |
| --- | ---: |
| 64 KiB | 1.0722x |
| 1 MiB | 1.0571x |
| full | 1.0518x |
| level 3 | 1.0678x |
| level 19 | 1.0530x |
| cold | 1.0596x |
| prepared | 1.0611x |
| sao | 1.1156x |
| xml | 1.0713x |
| mozilla | 1.0646x |
| nci | 1.0645x |
| samba | 1.0637x |
| reymont | 1.0607x |
| osdb | 1.0543x |
| x-ray | 1.0496x |
| ooffice | 1.0473x |
| webster | 1.0466x |
| mr | 1.0462x |
| dickens | 1.0418x |

Representative rows:

| Row | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| `sao.full.3.cold` | 1.2184x | 0.7882x |
| `sao.full.3.prepared` | 1.2219x | 0.7984x |
| `sao.1048576.3.cold` | 1.2446x | 0.8172x |
| `mozilla.1048576.3.cold` | 1.1038x | 0.7902x |
| `mozilla.1048576.3.prepared` | 1.1003x | 0.7909x |
| `nci.65536.19.cold` | 1.0624x | 0.6721x |
| `nci.65536.19.prepared` | 1.0781x | 0.8010x |
| `x-ray.65536.3.cold` | 1.1263x | 0.9440x |
| `x-ray.65536.3.prepared` | 1.1283x | 0.9973x |

## Changes aligned with libzstd

1. **Huffman fast loop layout (`290cb0b`).** `CompleteEntry` now stores
   `nbBits` in the low byte and the symbol in the high byte, matching
   libzstd's `HUF_DEltX1`. The four-stream reservoir loop loads one 16-bit
   entry, stores the high byte directly, and shifts the reservoir by the
   low byte, eliminating a per-symbol shift and reducing output-pointer
   spills. Quick paired screen: **+1.52%** geomean, SAO full L3 +5.04%,
   x-ray 64 KiB L3 prepared +9.08%, NCI 64 KiB L19 +0.67%.
2. **Huffman tree parse (`380a969`).** `parseLiteralsSection` no longer
   zeroes a 1026-byte optional `StdZstdHuffmanTree` on every block, and
   direct-weight headers use the linear canonical builder instead of
   Zig std's sort-based tree builder. Quick paired screen: **+1.42%**
   geomean, all 10 rows positive; Mozilla 1 MiB L3 cold/prepared
   +2.25%/+3.57%.
3. **FSE table spread (`800c963`).** Small no-low tables and mapped
   builders materialize symbol runs with 8-byte stores and spread them
   in a branchless two-pass loop (like libzstd's two-stage FSE table
   build) instead of a variable-trip nested loop. Quick paired screen:
   **+0.88%** geomean; Mozilla L3 prepared +2.24%, SAO full L3 +1.73%.
4. **Sequence-table and Huffman-state copies (`baf057f`).** Repeat-mode
   resolution is in place and copies only active states; table snapshots
   copy only active entries and avoid zeroing unused tails; the sequence
   decode cache stores active tables only; raw-mixed and generic-bulk
   snapshot callbacks use the same path; `decodeAllFseHuffmanSequences`
   receives the Huffman state by pointer. This removes 12 KiB+ per-block
   table copies (and the 5 KiB state copies). Quick paired screen:
   **+1.13%** geomean, all 8 rows positive; NCI 64 KiB L19 +2.69%,
   Mozilla 1 MiB L3 +1.37%/+1.47%.
5. **Huffman lookup fill width (`1ed3e1b`).** Complete-table range fills
   use 32/16-entry vector stores instead of 8-entry loops. Quick paired
   screen against the Huffman-layout candidate: **+0.40%** geomean;
   SAO full L3 +0.90%, NCI 64 KiB L19 +1.46%.

The branch also carries the previously prepared decode-integration
commits rebased onto main: lazy Dense symbol field loads, folded Dense
literal bounds, libzstd-style outer-chunked four-stream Huffman bounds,
dropping the narrow eight-symbol Huffman loop, and the proven Generic
FSE bulk executor.

## Rejected experiments

All rejected variants were measured with the same paired screen against
the then-current candidate and were not merged:

| Variant | Result | Reason |
| --- | --- | --- |
| Wide `ShiftingGroup` (`exp/zstd-wide-shifting-20261217`) | +0.25% geomean; SAO +0.66%, Mozilla L3 cold -0.39% | Below bar, mixed |
| Threshold normalized-count parser (`exp/zstd-ncount-20261217`) | +0.27% geomean; Mozilla L3 cold +1.20%, NCI 64 KiB -1.00%, x-ray 64 KiB -1.35% | Mixed small-frame regression |
| Full inline literal copies (`exp/zstd-literal-copy-20261217`) | -0.82% geomean; Mozilla L3 -2% | Code-size/loop regression |
| Narrow raw/RLE literal copies (`exp/zstd-litcopy-narrow-20261217`) | -0.31% geomean; Mozilla L3 prepared -2.16% | Rejected |
| Inline generic match append (`exp/zstd-match-copy-20261217`) | -1.15% geomean; NCI 64 KiB -3.45% | Rejected |
| Generic-bulk wildcopy append (`exp/zstd-fast-generic-20261217`, first form) | +0.89% geomean, SAO +2.24% | Fails guarded-output suffix contract (writes past decoded output) |
| Generic-bulk exact inline append (`exp/zstd-fast-generic-20261217`, exact form) | +0.10% geomean; SAO -0.51% | Neutral/negative |
| Raw-mixed wildcopy append (`exp/zstd-fast-raw-mixed-20261217`) | Not accepted | Fails guarded-output suffix contract |

Logs for every screen are retained under `raw/logs/`.

## Verification

Focused validation on the benchmarked candidate tree (`f0a8dc9`,
identical code tree to final main commit `1ed3e1b`):

- `zig fmt --check` on all changed Zig files and `git diff --check
  b0fe349..f0a8dc9`: passed.
- 29 focused Zstd test filters covering Huffman lookup/tree/streams,
  Generic bulk, raw-mixed oracle, sequence decode cache/table snapshot,
  FSE builders, no-low mapped kernels, source fused/linear/wrapped
  blocks, optional Huffman state, reusable output and literal copy:
  exit 0 for every filter; see `raw/focused-zstd-tests.log`.
- `taskset -c 1-6,9-14 zig build -j12 check check-wasm --summary all`:
  exit 0; `569/569` steps succeeded, `254/254` tests passed. Full log:
  `raw/check-wasm.log.xz`.

Full repository gate:

```sh
taskset -c 1-6,9-14 zig build -j12 test check check-wasm -Doptimize=ReleaseSafe --summary all
```

The full root `test` gate was **not completed** in this round: the
ReleaseSafe combined attempt was stopped after more than 17 minutes
compiling root tests, and the default Debug combined gate was stopped
while `vort-tests` was still running at about 18 minutes (historical
full `vort-tests` runtime: 121 minutes for 6288 tests). Gate status and
the pre-existing unfiltered `test-zstd` link gap (CRC runtime-dispatch
objects missing from that standalone build step) are recorded in
`raw/gate.log`. The whole-build `check check-wasm` pass and the focused
Zstd suites are green; the full `test` gate remains to be completed
before the final handoff sign-off.
