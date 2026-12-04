# Reusable Zstd and Brotli encoders still allocate per warmed call, 2026-12-04

This package holds the allocation audit that followed the Deflate hash
scratch reuse. It corrects the assumption that only the Deflate facades
lacked retained planning state, and it records the first retention slices
for the other two codecs. Nothing here is a timing claim: the machine ran a
full gate during the audit, so only allocation events and wire identity were
measured.

## Method

Each reusable encoder encoded one 1 MiB input four times, then a second 1 MiB
input of the same shape once more. A counting allocator wrapped the encoder's
allocator and counted the allocation, resize and remap events of that warmed
call. A tracing variant printed a stack trace for the first twelve events.
The input mixes a 32-bit congruential generator with every fifth byte copied
from 6000 bytes back, so it has both literals and matches.

`warm-audit.zig` is the first count with `std.testing.FailingAllocator`
(allocations and resizes counted separately; a call with every later
allocation denied fails with `OutOfMemory` in every row).
`warm-audit-capture.zig` and `zstd-audit-capture.zig` are the tracing and
wire-capture executables: copy them into `src/`, build with
`zig build-exe -O ReleaseSafe -femit-bin=... src/<name>.zig` (the Brotli one
also links the `record_optimal_object.zig` kernel object), and run from a
directory of your choice; they write the captured wires to stdout and the
event counts to stderr. `baseline-allocation-traces.txt.gz` holds the traces
of the baseline.

## Warmed-call allocation events

An event is one allocation, resize or remap request made by the warmed call.

| Encoder call | Level | Baseline | After the retention slices |
| --- | ---: | ---: | ---: |
| `LevelFrameEncoder.encodeScratch` | 1 | 76 | **3** |
| `LevelFrameEncoder.encodeScratch` | 3 | 143 | **24** |
| `LevelFrameEncoder.encodeScratch` | 7 | 2,818 | **1,078** |
| `LevelFrameEncoder.encodeScratch` | 19 | 3,093 | **1,391** |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q5 | 748 | **76** |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q8 | 2,052 | **1,338** |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q11 | 27,118 | **24,326** |

The captured wires are byte-identical before and after: 3,883,036 bytes over
Zstd levels 1, 3, 7 and 19, and 2,914,423 bytes over Brotli q5, q8 and q11.

## Baseline sites and the slices

- Zstd level 1 allocated in `emitSmallHuffmanLiteralBlock` (a fresh Huffman
  tree list and payload list per block), `emitHuffmanLiteralsSectionWithPlan`
  (four fresh literal streams of about 48 KiB per block) and
  `emitFseNormalizedCount`. `SmallHuffmanEmitScratch` now retains those lists
  in `NativeBlockEncodeScratch`.
- Zstd levels above 3 fell back to the one-shot level function, which
  builds a fresh frame encoder for the primary frame and for every adaptive
  split candidate. The ladder now runs through the level encoder's retained
  primary encoder.
- Zstd level 3 added the controlled search index: a 32 Ki prefix head, the
  sampled prefix nodes, the block links and a per-block head, about 1.3 MiB
  per 128 KiB block. `IndexScratch` retains them in the same block scratch.
- Zstd level 3 also allocated the controlled search index per block: a
  32 Ki prefix head, the sampled prefix nodes, the block links and a
  per-block head, about 1.3 MiB per 128 KiB block. `IndexScratch` retains
  them in the same block scratch.
- Brotli q5 allocated in `literal_context_split.chooseSuffix`, in
  `considerPlannedMetaBlockPolicy` and, for most of its bytes, in
  `lz77.optimalPlanAlloc`. The planned encoder state now owns an
  `OptimalScratch` and plans through `optimalPlanReuse`, it owns the
  literal-context proposal workspace, so a meta-block whose literal histogram
  repeats the retained one reuses the cached proposals, and the optimal
  plan's command list is retained.
- Brotli also built the context search's analysis histograms, tree score
  cache and entropy weight table for every search that missed the cache.
  `SearchBuffers` retains them: two analysis buffers alternate between the
  current search and the published one.

## Validation

The full gate on `94880aa5`, the HEAD that carries the four retention
commits and this package (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe`, 13:33–16:11), passed: **426/426 steps, 6144/6146
tests, 2 skipped, exit 0**. Its log carries the two known `failed command`
noise lines; the Build Summary is authoritative. Focused ReleaseSafe runs
cover the new tests (`optimal_scratch_reuse_tests.zig`,
`literal_scratch_reuse_tests.zig`) and the memory, retained-capacity,
parallel, literal and Huffman suites of both codecs.

The full gate on `a054fdf9`, which adds the context search buffers and the
retained optimal command list, passed with 426/426 steps, 6145/6147 tests and
2 skipped (16:50–19:27, `full-gate-a054fdf9.log.gz`).

The full gate on `6b11758f`, which adds the level encoder's retained
adaptive ladder, passed with 426/426 steps, 6146/6148 tests and 2 skipped
(19:40–23:06 on a cleared build cache, `full-gate-6b11758f.log.gz`).

## What remains

- Zstd levels 7 and 19 keep 1,078 and 1,391 events per MiB in the HQ path:
  the literal section emitters reached without a scratch, the allocating
  LZ77 planners the match planner still calls, per-block record buffers,
  entropy candidates and table construction.
- Brotli keeps the long tail of the meta-block candidate evaluation: the
  adaptive literal split, the command and distance split search, the
  distance parameter alternative and the entropy models allocate per policy;
  q5 keeps 76 events per MiB and q11 24,326.
- The retained buffers join each codec's requested-heap ledger, so a cap
  below the retained capacity is refused before any byte changes.
