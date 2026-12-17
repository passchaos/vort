# Zstd decoder: streamlined split Huffman sequence executors, 2026-12-17

Decision: **ACCEPTED**. The candidate is main commit
`e0d08df0b0b6dc04d3c445e1e0817440a118a27b` on top of
`f177b1c` (code tree before this change matches the previously
benchmarked `f0a8dc9` / `1ed3e1b` decoder). It streamlines the three
Huffman split sequence executors used by the medium, dense, and wide
paths.

## Whole-frame matrix

Paired single-core matrix on the 72 frozen Zstd fixtures
(`/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216`,
manifest SHA256 `9600fb0ae6861cd1e6d098a24084dabb83b0a70984a8a4577d160eea4685405d`),
144 rows (12 corpora x 3 sizes x 2 levels x cold/prepared), 2 visits,
4 children per visit (`BCBC`/`CBCB`), 8 children per row, 1152 retained
child reports, 6 paired rounds per report. CPU: Intel Core i7-10700K
@ 3.80 GHz, pinned to CPU 0; Zig 0.16.0 `ReleaseFast`, target CPU
`skylake+pku+sgx`; one thread. Reference: pinned libzstd 1.6.0
`/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0`.

CPU 15 was occupied by a concurrent benchmark session on this host, so
this matrix was moved to CPU 0 and collected with `raw/matrix-robust.py`.
Each child is retained only when its child CPU-time/wall-time ratio is
at least `0.97`, the max/min ratio among its six Vort or reference pair
timings is at most `1.45`, and the sibling CPU busy-tick delta is at
most `5`; otherwise the child is discarded and rerun (up to 16 attempts).
The same paired order, warmups, rounds, validation, and provenance
checks as `matrix.py` are preserved. Raw samples for every retained
child are in `raw/runs.json.xz`; the per-row summary is
`raw/summary.json`.

| Metric | Value |
| --- | ---: |
| Rows | 144 |
| Candidate / baseline geomean throughput | **1.03299x** (+3.30%) |
| Bootstrap 95% CI (row resampling) | **[1.02847x, 1.03798x]** |
| Worst row | 0.98753x (`nci.1048576.19.prepared`) |
| Best row | 1.23546x (`nci.65536.19.prepared`) |
| Rows below 0.98x | **0** |
| Rows below 0.99x | 3 |
| Candidate / libzstd geomean | 0.90263x (baseline 0.87497x) |

| Group | Candidate / baseline geomean |
| --- | ---: |
| 64 KiB | 1.0425x |
| 1 MiB | 1.0270x |
| full | 1.0295x |
| level 3 | 1.0333x |
| level 19 | 1.0327x |
| cold | 1.0320x |
| prepared | 1.0340x |
| dickens | 1.0396x |
| mozilla | 1.0080x |
| mr | 1.0315x |
| nci | 1.0350x |
| ooffice | 1.0443x |
| osdb | 1.0540x |
| reymont | 1.0332x |
| samba | 1.0248x |
| sao | 1.0395x |
| webster | 1.0319x |
| x-ray | 1.0421x |
| xml | 1.0128x |

Representative rows:

| Row | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| `nci.65536.19.cold` | 1.1700x | 0.7979x |
| `nci.65536.19.prepared` | 1.2355x | 0.9895x |
| `x-ray.65536.19.prepared` | 1.0947x | 0.9334x |
| `sao.65536.19.prepared` | 1.0922x | 1.0236x |
| `ooffice.65536.3.prepared` | 1.0886x | 0.9907x |
| `osdb.65536.3.cold` | 1.0715x | 0.9026x |
| `dickens.1048576.3.cold` | 1.0452x | 0.9290x |
| `sao.full.3.cold` | 1.0298x | 0.8122x |
| `mozilla.1048576.3.prepared` | 0.9995x | 0.7888x |
| `nci.1048576.19.prepared` | 0.9875x | 0.8975x |

## Changes

All changes are in `src/zstd.zig` (`e0d08df`).

1. **Medium split executor.** The hot wildcopy path copies a 16-byte
   literal window unconditionally when `literal_len <= 16`, matching
   libzstd and removing the per-sequence zero-literal branch. The rare
   non-wildcopy path is outlined into a `noinline` cold helper. Field
   extraction uses `ShiftingGroup` instead of the immutable `Group`
   consumed cursor. The repeated-offset pointer is hoisted out of the
   loop, and the last sequence is handled outside the hot loop so the
   loop no longer computes `is_last_sequence` transition/expectEnd
   branches. Branch hints mark the ungrouped and bulk-literal paths
   unlikely. The last-sequence helper preserves the prior state
   contract: grouped last sequences keep incoming states, while
   ungrouped last sequences advance to each entry's `next_state` with
   zero transition delta.
2. **Dense split executor.** Hoists the repeated-offset pointer,
   handles the last sequence outside the hot loop with the same
   state-contract-preserving helper, and marks the ungrouped and
   bulk-literal paths unlikely.
3. **Wide split executor.** Uses `ShiftingGroup` for the
   `use_wide_copies` instantiation, hoists the repeated-offset pointer,
   splits the last sequence for the wide-copy path into a cold helper
   that preserves the same last-state contract, and marks ungrouped and
   rare bulk-literal paths unlikely.

## Rejected experiments

| Variant | Result | Reason |
| --- | --- | --- |
| Branchless `ShiftingGroup.readBranchless` for the three extra fields in the medium executor | NCI 64 KiB L19 regressed about 7–8% in a preliminary paired screen | Extra mask/shift work and register pressure outweighed removed branches |
| Normalized-count parser threshold/remaining rewrite (`normalized_counts.zig`) | 0.99686x geomean over 8-row robust screen; NCI -0.2%, SAO -0.6%, x-ray -0.8% | Neutral/negative; reverted |

## Verification

Focused validation on `e0d08df`:

- `zig fmt --check src/zstd.zig` and `git diff --check`: passed.
- 18 focused Zstd test filters covering the split Huffman all-FSE
  oracle, dense sparse-literal selection, Generic bulk, raw-mixed
  oracle, sequence table snapshots, shifting field groups, Huffman
  lookup, source fused linear/wrapped blocks, source Huffman/compressed
  block/frame execution, sequence metadata, optional Huffman state,
  treeless Huffman reuse, reusable output limits, in-place frame decode,
  and decoded counts: exit 0 for every filter; see
  `raw/focused-zstd-tests.log`.

Whole-build verification passed (`raw/gate.log`): `taskset -c 1-6,9-14
zig build -j12 test check check-wasm --summary all` exited 0 with
`Build Summary: 573/573 steps succeeded; 6548/6550 tests passed (2 skipped)`.
The full gate log is `raw/root-gate.log.xz`.
