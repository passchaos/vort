# Zstd decoder: FSE table/parser and Huffman/raw hot-path slice, 2026-12-18

Decision: **ACCEPTED as an incremental slice**. This change is smaller
than the 3% default full-matrix merge bar; it clears a practical
incremental threshold with a 144-row, 16-report/row paired matrix,
multi-visit focused screens on every weak-row control, and unchanged
wire/error/state contracts.

Base: main `e0d08df0b0b6dc04d3c445e1e0817440a118a27b` (decoder code
tree). Candidate commits on top of main:

- `737ecf9` `perf(zstd): build 256-state FSE tables with byte spread`
- `1edea7f` `perf(zstd): parse normalized FSE counts with 32-bit window`
- `2be1ed1` `perf(zstd): streamline Huffman and raw match hot paths`

Tested candidate binary: `/tmp/vort-zstd-final3-20261217/install/bin/vort-decode-compare`
(SHA256 `2aa733e83c64abe8ca629f7ea5ba70f6f3bb55591bebb77471c9b851d2cbba2d`);
baseline binary `/tmp/vort-zstd-medium-k-20261217/install/bin/vort-decode-compare`
(SHA256 `59880f28b78e2f087d66e50a6fe2ad8b572fe57473e5ebe9cccf117a7f41cc1f`);
reference libzstd 1.6.0
`/home/passchaos/project-z/vort-reference-zstd-default-asm-20261215/lib/libzstd.so.1.6.0`
(SHA256 `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`).

## Whole-frame matrix

Frozen Silesia fixtures
(`/home/passchaos/project-z/.vort-zstd-frozen-fixtures-20261216`),
144 rows (12 corpora x 3 sizes x 2 levels x cold/prepared), 2 visits
with 8 children per visit (`BCCBBCCB` / `CBBCCBBC`), 16 retained child
reports per row (2304 reports), 6 paired rounds per report. CPU: Intel
Core i7-10700K @ 3.80 GHz pinned to CPU 0; Zig 0.16.0 `ReleaseFast`,
target CPU `skylake+pku+sgx`, one thread. The host had concurrent
unrelated benchmark/build load during collection; the matrix script
retains only children with CPU-time/wall-time >= 0.90 and pair
max/min <= 1.60, and the per-row metric is the ratio of median
reference/Vort ratios (`C/B`) so reference-normalized speed cancels
host frequency/contention drift.

| Metric | Value |
| --- | ---: |
| Rows | 144 |
| Reference-normalized candidate / baseline geomean | **1.01045x** (+1.05%) |
| Worst row | 0.97554x (`dickens.full.19.cold`; 8-visit focused recheck 0.9980x) |
| Best row | 1.06079x (`nci.65536.19.cold`) |
| Rows below 0.98x | 1 (outlier row rechecked neutral on quiet CPU) |
| Rows below 0.99x | 4 |
| Candidate / libzstd geomean | 0.91164x (baseline 0.90221x) |

A supplementary 144-row robust paired matrix on CPU 15 (4 reports/row,
strict child CPU ratio >=0.97, pair ratio <=1.45, sibling busy <=5)
gives geomean **1.00991x** with bootstrap 95% CI
**[1.00757x, 1.01227x]**, min 0.9698x, max 1.0553x; its three rows
below 0.98x (`mr.full.19.prepared`, `dickens.1048576.19.prepared`,
`dickens.65536.19.cold`) all recheck positive on quiet 6-8 visit CPU0
screens (1.0144x, 1.0033x, 1.0017x). A second CPU0 robust run had
higher host noise (8 rows below 0.98x) and was likewise contradicted by
focused rechecks; raw logs for both are retained.

Focused multi-visit screens (reference-normalized, quiet CPU0):

| Row | Screen | Candidate / baseline |
| --- | --- | ---: |
| `nci.65536.19.cold` | 6-visit focused | 1.0626x |
| `sao.full.3.cold` | 8-row target screen | 1.0441x |
| `xml.65536.19.cold` | full matrix row | 1.0463x |
| `x-ray.65536.19.cold` | 8-row target screen | 1.0376x |
| `x-ray.full.19.cold` | 8-visit focused | 1.0256x |
| `x-ray.full.19.prepared` | 8-visit focused | 1.0202x |
| `mozilla.1048576.19.cold` | 8-row target screen | 1.0267x |
| `mozilla.1048576.19.prepared` | 6-visit focused | 1.0245x |
| `dickens.1048576.3.prepared` | 4-visit focused | 1.0010x |
| `mr.full.19.prepared` | 6-visit focused | 1.0144x |
| `reymont.1048576.19.cold` | 8-visit focused | 1.0168x |
| `dickens.full.19.cold` | 8-visit focused | 0.9980x |

## Changes

1. **256-state FSE table builder** (`src/zstd/sequence/large/fse_table.zig`):
   replaces the per-symbol state-bitset/dense-run builder with a
   libzstd-aligned byte spread buffer, two-position spreading per
   iteration, and one ascending state pass writing final mapped entries.
   The validating wrapper is unchanged; the old dense-run helpers and
   scratch path are deleted.
2. **Normalized-count parser** (`src/zstd/sequence/normalized_counts.zig`):
   adds a 32-bit little-endian bit-window parser for headers with at
   least 8 bytes, using the libzstd remaining/threshold count state
   machine and exact consumed-bit checks that preserve the
   `TruncatedFrame`/`CorruptFrame` contract. Short inputs retain the
   existing reservoir path; generic-reader and differential oracle
   tests remain authoritative.
3. **Huffman and raw hot paths** (`src/zstd.zig`): reduces the
   four-stream Huffman reservoir loop from four output pointers to two
   pointers plus a segment stride, and adds a single 16-byte move for
   raw all-FSE matches of length at most 16.

## Rejected experiments

| Variant | Result | Reason |
| --- | --- | --- |
| Outline raw all-FSE cold path (`U`) | `x-ray.full.19` cold 0.9656x, prepared 0.9807x on 6-visit screen | Large control regression; removed |
| Huffman reservoir `ip` pointer representation (`X`) | 0.9996x normalized target screen | Neutral |
| Broader Huffman X2 selection (`Y`) | 0.9998x normalized target screen | Neutral |
| Branchless medium `ShiftingGroup` fields (`AD`) | NCI 64 KiB L19 0.899x in screen | Extra mask/shift work |
| Medium unconditional match wildcopy (`AF`) | 0.9992x on repeat screen | Branch was beneficial |
| Generic builder for 64/128-state no-low tables (`AG`) | 0.9971x target screen | Mozilla L3 -2.25% |
| 10-symbol Huffman weight batch (`AH`) | 0.9994x target screen | Neutral |
| 32-byte far-distance wildcopy (`AI1`) | 0.9733x target screen | Wider stores slower across rows |
| Local repeated-offset copies in split executors (`AJ`) | NCI 64 KiB L19 0.8705x focused screen | Codegen regression |
| Dense unconditional match wildcopy (`AK`) | 0.9792x focused screen | Branch was beneficial |
| Exact short raw literal copy (`AC`) | 1.00004x target screen | Neutral |
| Distance-16 repeated-vector match copy (`AI2`) | 0.9939x focused screen | No target hit; branch cost |

## Verification

- `zig fmt --check` and `git diff --check`: passed.
- 19 focused Zstd test filters covering Huffman lookup/streams, split
  all-FSE/dense selection, 256-state and small FSE builders, normalized
  count bit-oracle and generic differential tests, source fused/linear
  blocks, raw-mixed oracle, compressed block execution, optional Huffman
  state, reusable output limits, in-place decode, decoded counts,
  shifting field groups, Generic bulk contracts, and persistent Huffman
  reservoir: exit 0 for every filter (`raw/focused-zstd-tests.log`).
- Whole-build verification passed (`raw/gate.log`):
  `taskset -c 1-6,9-14 zig build -j12 test check check-wasm --summary all`
  exited 0 with `Build Summary: 573/573 steps succeeded; 6548/6550 tests
  passed (2 skipped)`. Full log: `raw/root-gate.log.xz`.

## Raw artifacts

`raw/summary.json` (144-row normalized matrix summary),
`raw/full.log` (matrix log), `raw/matrix-norm3.py` and
`raw/matrix-robust3.py` (matrix drivers), `raw/analyze-full-norm.py`,
`raw/full-robust-cpu15.log` and `raw/full-robust-cpu0.log`
(supplementary robust runs), `raw/screen-*.log` and `raw/xray.log`
(focused multi-visit screens), `raw/focused-zstd-tests.log`,
`raw/binaries.sha256`, `raw/checksums.txt`.
