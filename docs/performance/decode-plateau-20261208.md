# Decoder performance plateau, 2026-12-08

This note consolidates the current-source baseline and the design space that
has already been measured and rejected, so the next decoder experiment starts
from a new structure instead of repeating a local variant.

## Current baseline

The [2026-12-08 cold matrix](decode/current-baseline-20261208/README.md) runs
the same 216 rows and pinned references as December 6:

| Codec | 64 KiB | 1 MiB | full | All 72 rows | Throughput |
| --- | ---: | ---: | ---: | ---: | ---: |
| Deflate / libdeflate 1.26 | 1.1684 | 1.1070 | 1.1458 | 1.1401 | 87.71% |
| Zstd / libzstd 1.6.0 | 1.1835 | 1.2326 | 1.2212 | 1.2123 | 82.49% |
| Brotli / libbrotli 1.2.0 | 1.2318 | 1.1513 | 1.2159 | 1.1992 | 83.39% |

Weakest rows: Zstd `mozilla` 1 MiB L3 1.6103, Brotli `x-ray` 64 KiB q6
1.5869, Brotli `nci` 64 KiB q11 1.5495, Deflate `mr` 64 KiB L6 1.2436.

## Exhausted Zstd decode space

- [Register-pressure screen](../data/zstd-dense-register-screen-20261123/README.md):
  repeat offsets in registers 0.9967 (CI includes parity), 8-byte short-match
  copy 13% slower, bit-window reservoir 7-14% slower, batched field/copy split
  6-12% slower, dense executor for every four-stream section loses 6% on
  binary.
- [Downloads corpus](../zstd-downloads-corpus.md): fixed-71 branch removal
  0.9786, 32/64-byte wildcopy tiers slower, packed states in one `u32`
  0.9718, persistent Huffman reservoir 0.9919; the compact medium executor
  won 1.12x on a large SVG.
- [2026-12-08 out-of-line literal copy](zstd/dense-literal-out-of-line-20261208.md):
  1.00186 over 72 rows, control drift.
- [2026-12-08 forced-wide split screen](zstd/forced-wide-split-20261208.md):
  1.01138 overall; wide wins on large L19 rows and loses on 64 KiB rows, so a
  size-only classifier has about one percent of measured upside.
- [December 6 entry field loads](decode/zstd-entry-fields-brotli-tree-cache-20261206/README.md):
  4.09% landed; every later local executor change was neutral or worse.

The executor is bounded by register allocation and out-of-order overlap. The
remaining 12.38% match-source load needs a copy shape that does not add an
unpredictable branch, and the profile points to a more compact sequence-state
representation rather than more source-level branches or live scalars.

## Exhausted Brotli decode space

- Five-change bundle 1.0052, six-change bundle 1.0066, seven-change bundle
  1.0124 with eleven rows below the 0.98 floor. The q6 and q11 rows take
  different literal loops; edits to the executor shift code layout and move
  the flat q6 rows by 3%.
- [2026-12-08 context-independent reservoir split](br/context-reservoir-split-20261208.md):
  0.99633 overall, q6 0.98426, q11 1.00855; preserving q11 exactly would still
  leave about 0.8%.
- The December 6 packed-tree cache landed 1.48% and repaired the full
  `mozilla` q11 cliff.

The next Brotli gain needs the context-dependent code to stay byte-identical
while a separately compiled context-independent loop carries the reservoir, or
a new literal loop that shortens the serial chain without changing layout.

## Exhausted Deflate decode space

- The total-bit block decoder with stride runs moved the 72-row ratio from
  70.29% to 87.62%; the checked tail repair is in `72875b7d5`.
- The copy dispatch tests the common short match first; the remaining gap is
  about seven instructions per token, and the literal-versus-length branch
  misses are shared with libdeflate. Local loop edits were exhausted on
  December 6.

## Conditions for the next experiment

A next attempt should meet at least one of these structural conditions, and
must keep the other codecs' rows within the 0.98 control floor:

1. A new compact sequence-state representation that reduces live values
   without adding a branch or a second pass.
2. A classifier-backed executor choice backed by measured per-shape rows, not
   a size-only threshold.
3. A separately compiled literal loop that leaves the other mode's code
   byte-identical and demonstrably shortens the serial chain.

The acceptance gate remains the 72-row matched matrix: at least 3% geometric
mean with a confidence interval excluding parity, weak-row improvement of at
least 20% when repairing a cliff, and no control row below 0.98. No production
change accompanies this consolidation.

## Rejected: u16 Zstd sequence states

Narrowing the three FSE states in `SequenceDecodeState` from `usize` to
`u16` requires casts across the parser, executor and cursor APIs, while
x86-64 registers are 64-bit and the reference libzstd also uses `size_t`
FSE states. The prototype was abandoned at the compile stage. A compact
state representation needs a different packing or ownership design, not a
field-width change.

## Rejected: 16-byte Zstd literal copy

A 16-byte unconditional literal copy in the dense wildcopy path (with a
`literal_offset + 16 <= literals.len` tail guard) removed the 1-byte and
2..15-byte literal branches. The 1 MiB matrix moved the Zstd time ratio from
**1.23572** to **1.23080**, but the 95% intervals overlap
(1.2327-1.2390 versus 1.2281-1.2334). The result does not establish a gain
and is below the 3% bar; the change was reverted.

## Current-source 1 MiB recheck, 2026-12-08

A 1 MiB recheck on `4f5f42b` (the decode code is unchanged since `1c4af02`;
the later commits are Brotli encoder and documentation changes) gives time
ratios Brotli 1.1508, Deflate 1.1094 and Zstd 1.2357, all within noise of the
baseline table above. The 1 MiB throughputs are 86.9%, 90.1% and 80.9%.

A full 216-row cold recheck on the same source gives all-72-row ratios
Deflate **1.1390** (87.79%), Zstd **1.2124** (82.48%) and Brotli **1.2013**
(83.24%), within noise of the baseline table. The plateau numbers are
current; no decode regression came from the encoder work.
