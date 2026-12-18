# Zstd decoder: packed FSE entry construction and repeat-table snapshots, 2026-12-18

Decision: **ACCEPTED as an incremental slice**. On a 144-row
reference-normalized paired whole-frame matrix the candidate improves
**1.01052x** geomean over the sequence-hotpath baseline, lifts
candidate/libzstd 1.6.0 geomean from 0.96705x to 0.97722x, and reduces
paired-run instructions across every targeted corpus. Wire bytes, error
contracts, streaming state retention, and output limits are unchanged.

Base: main `3a81fe0` (docs commit; code tree `fb15c67`). Candidate
commits on top of main:

- `551bdda` `perf(zstd): pack mapped FSE entries with transition table`
- `c1f6404` `perf(zstd): skip repeat table snapshots`

Tested candidate binary
`/home/passchaos/project-z/vort-zstd-binaries-20261218/candidate8`
(SHA256 `5bea51cfda59f2e8e65368fe786a1b4117f499f3a89e86aa11d5c80e48461623`);
baseline binary
`/home/passchaos/project-z/vort-zstd-binaries-20261218/candidate5`
(SHA256 `c3f5f27b83ab41f2b3789b73ac047d4d8461a33b701afe763e3c28f34f72bb99`,
built from `fb15c67`);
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
<= 0.08; 88 of 576 children needed retries (max 29), and all 576
retained children qualified (min CPU ratio 0.955, max pair ratio 1.419,
max sibling busy 0.08). CPU: Intel Core i7-10700K @ 3.80 GHz pinned to
CPU 3 (SMT sibling CPU 11); Zig 0.16.0 `ReleaseFast`, target CPU
`skylake+pku+sgx`, one thread. The host had concurrent unrelated build
activity during collection.

| Metric | Value |
| --- | ---: |
| Rows | 144 |
| Reference-normalized candidate / baseline geomean | **1.01052x** (+1.05%) |
| Worst row | 0.8289x (`webster.65536.3.prepared`; CPU13 recheck 1.0005x) |
| Best row | 1.2659x (`reymont.65536.3.cold`) |
| Rows below 0.98x | 6 (weak-row CPU13 rechecks below) |
| Candidate / libzstd geomean | 0.97722x (baseline 0.96705x) |
| Rows at or above libzstd 1.6.0 | 41 of 144 |

Per-corpus geomean (candidate / baseline): reymont 1.0297x, nci 1.0225x,
sao 1.0160x, mr 1.0159x, xml 1.0125x, osdb 1.0089x, samba 1.0087x,
mozilla 1.0066x, webster 1.0041x, x-ray 1.0025x, dickens 1.0023x,
ooffice 0.9968x.

Key rows (candidate / baseline norm and candidate / libzstd):

| Row | Norm | Candidate / libzstd |
| --- | ---: | ---: |
| `mozilla.1048576.19.cold` | 1.0151x | 0.8411x |
| `mozilla.1048576.19.prepared` | 1.0227x | 0.8469x |
| `x-ray.1048576.19.cold` | 1.0032x | 0.9482x |
| `x-ray.full.19.cold` | 1.0189x | 0.9161x |
| `sao.full.3.prepared` | 1.0305x | 0.9420x |
| `nci.65536.19.prepared` | 1.0252x | 1.0995x |
| `dickens.1048576.3.prepared` | 1.0075x | 1.0008x |
| `samba.full.19.cold` | 1.0207x | 0.8795x |
| `xml.full.19.prepared` | 1.0232x | 0.8967x |

The six rows below 0.98x were rechecked on CPU 13 with the same child
layout and iteration counts (`raw/recheck-cpu13/`,
`raw/recheck-summary.json`); both lifecycle rows were rechecked for each
weak row:

| Row | Full matrix | CPU13 recheck |
| --- | ---: | ---: |
| `webster.65536.3.prepared` | 0.8289x | 1.0005x |
| `ooffice.1048576.19.cold` | 0.9004x | 1.1377x |
| `mozilla.full.3.prepared` | 0.9336x | 1.0066x |
| `dickens.full.19.cold` | 0.9604x | 1.0459x |
| `webster.full.19.cold` | 0.9657x | 1.0167x |
| `mr.full.19.prepared` | 0.9779x | 1.0197x |

The same CPU13 pass measured the paired lifecycle controls at
webster.65536.3.cold 1.0081x, ooffice.1048576.19.prepared 1.0054x,
mozilla.full.3.cold 1.0198x, dickens.full.19.prepared 0.9335x (matrix
1.0283x), webster.full.19.prepared 0.9736x (matrix 1.0749x), and
mr.full.19.cold 1.0012x. The host remained noisy, so the recheck also
retains two opposite-direction lifecycle rows; the clean target screen
on CPU 3 (`raw/robust-target-summary.json`) measured mozilla 1 MiB L19
1.0071x-1.0104x, x-ray 1 MiB L19 0.9956x-1.0102x, nci 64 KiB L19
1.0166x-1.0469x, dickens 1 MiB L3 0.9906x-1.0118x, sao full L3
1.0119x-1.0142x, and xml full L19 0.9985x-1.0084x (12-row geomean
1.01010x).

Perf `instructions:u` over identical paired runs (vort plus pinned
libzstd; reference instructions unchanged, so the vort-only reduction
is larger than the paired total) decreased by 0.22% on mozilla 1 MiB
L19 prepared, 0.28% on x-ray 1 MiB L19 prepared, 0.18% on dickens
1 MiB L3 prepared, 0.21% on sao full L3 prepared, 0.32% on samba full
L19 prepared, and 0.06% on xml full L19 prepared.

## Changes

1. **Packed mapped FSE entries** (`src/zstd/sequence/fse_entry.zig`,
   `fse_builder.zig`, `small/compact_no_low.zig`,
   `large/fse_table.zig`):
   - Precomputes transition rows for accuracy logs 5-9 once at comptime:
     each 32-bit word carries `(next_state << state_bits) - table_size`
     in bits 0..15 and `state_bits` in bits 24..31 for every reachable
     next-state counter (including counters above `table_size`).
   - Builders precompute one 64-bit entry template per symbol
     (`base | additional_bits << 48`) and emit one packed 64-bit store
     per state instead of four narrow field stores; the entry type is
     checked at comptime for the sequence-symbol layout and little-endian
     byte order, with the field-wise fallback retained for other layouts.
   - The redundant `next_state == 0` error branch in the mapped builder
     is replaced by a debug assertion after the existing normalized-total
     and spread-length checks prove every spread symbol has positive
     next-state; corrupt-input behavior is unchanged.
2. **Repeat-table snapshot skip** (`src/zstd.zig`):
   - `SequenceModeSpec` records the wire `repeat_mask` while parsing
     (and preserves it through by-value resolution; cached non-repeat
     specs reset it).
   - `snapshotSequenceTables` no longer copies a table whose wire mode
     was repeat, because the resolved table was copied from
     `previous_tables` for decoding and `previous_tables` already holds
     it. Compressed/predefined/RLE fields still snapshot as before.

## Rejected experiments

None in this slice; the previous slice's rejected list remains in
`zstd/decode-sequence-hotpaths-20261218/README.md`.

## Verification

- `zig fmt --check src/zstd.zig src/zstd/sequence/fse_entry.zig
  src/zstd/sequence/fse_builder.zig src/zstd/sequence/small/compact_no_low.zig
  src/zstd/sequence/large/fse_table.zig` and `git diff --check`: passed.
- Focused Zstd test filters covering the new transition-row and packed
  entry tests, mapped/no-low builder oracles, split all-FSE decode,
  large raw-literal all-FSE streaming, repeat RLE/mixed table decoding,
  cached sequence specs, and decoder handle layout: exit 0
  (`raw/focused-zstd-tests.log`).
- Full gate (`raw/gate.log`, `raw/gate-exit.txt`):
  `taskset -c 1-6,9-14 zig build -j12 test check check-wasm --summary all`
  exited 0 with `Build Summary: 573/573 steps succeeded; 6552/6554 tests
  passed (2 skipped)`. Zig emitted `failed command:` diagnostics for
  successful steps that wrote stderr (including the WASI node gate); the
  process exit code was 0 and the final Build Summary is green.

## Raw artifacts

`raw/summary.json` (144-row normalized matrix summary), `raw/fullscreen.log`
(matrix log), `raw/full_screen.py` (matrix driver), `raw/robust_screen.py`
and `raw/recheck-cpu13/` + `raw/recheck-summary.json` (CPU13 weak-row
rechecks), `raw/robust-target-cpu3/` + `raw/robust-target-summary.json`
(target-row robust screen), `raw/binaries.sha256` (baseline, candidate,
and reference hashes), `raw/gate.log` and `raw/gate-exit.txt` (full gate
output and exit code), `raw/focused-zstd-tests.log`.
