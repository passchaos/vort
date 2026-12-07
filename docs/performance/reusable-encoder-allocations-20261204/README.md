# Reusable Zstd and Brotli encoders still allocate per warmed call, 2026-12-04

This package holds the allocation audit that followed the Deflate hash
scratch reuse. It corrects the assumption that only the Deflate facades
lacked retained planning state, and it records the first retention slices
for the other two codecs. The audit ran while a full gate held the machine,
so it measured only allocation events and wire identity. The
[throughput section](#throughput-of-the-retention-batches) was added after
the last gate, and the [level ladder observation](#zstd-level-ladder-observation)
followed from it.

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
- Zstd level 3 allocated the controlled search index per block: a 32 Ki
  prefix head, the sampled prefix nodes, the block links and a per-block
  head, about 1.3 MiB per 128 KiB block. `IndexScratch` retains them in the
  same block scratch.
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

## Throughput of the retention batches

The allocation counts say nothing about time, so the same three public calls
were timed after the last gate on the quiet machine:
`LevelFrameEncoder.encodeScratch`,
`PlannedStreamEncoder.encodeChunksScratchWithOptions` and, as a control,
`RawDeflateEncoder.encodeLevelAlloc`. The probes were built in ReleaseFast
for `skylake+pku+sgx` at `ffad89b2` (new) and at `1b70bb34` (old, the
revision before the first Zstd and Brotli retention commit), each linking
the kernel objects of its own revision. No Deflate source differs between
the two revisions, so the Deflate rows show the spread of an unchanged path.

Each row runs nine alternating pairs of fresh processes on logical CPU 15
and flips the order every pair. A process warms the encoder with three calls
and times one batch. The table gives the median per-call time over the nine
processes of each side, and a ratio below 1 means the new code is faster.
The inputs are the frozen Silesia prefixes of the decode matrix. Every row
returned the same wire on both sides.

| Zstd row | Old ms | New ms | New / old |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB, L1 | 0.825 | 0.828 | 1.0036 |
| `dickens` 1 MiB, L1 | 13.828 | 13.968 | 1.0101 |
| `mozilla` 1 MiB, L1 | 10.000 | 10.066 | 1.0067 |
| `dickens` 64 KiB, L3 | 2.840 | 2.773 | 0.9765 |
| `dickens` 1 MiB, L3 | 59.576 | 57.092 | 0.9583 |
| `mozilla` 1 MiB, L3 | 63.646 | 60.747 | 0.9545 |
| `dickens` 64 KiB, L7 | 21.859 | 20.917 | 0.9569 |
| `dickens` 1 MiB, L7 | 344.496 | 343.919 | 0.9983 |
| `mozilla` 1 MiB, L7 | 256.872 | 254.146 | 0.9894 |
| `dickens` 64 KiB, L19 | 35.246 | 34.862 | 0.9891 |
| `dickens` 1 MiB, L19 | 346.603 | 346.023 | 0.9983 |
| `mozilla` 1 MiB, L19 | 258.402 | 256.023 | 0.9908 |

| Brotli row | Old ms | New ms | New / old |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB, q5 | 19.861 | 18.898 | 0.9515 |
| `dickens` 1 MiB, q5 | 317.088 | 301.027 | 0.9493 |
| `mozilla` 1 MiB, q5 | 1,547.049 | 1,496.937 | 0.9676 |
| `dickens` 64 KiB, q8 | 32.235 | 31.077 | 0.9641 |
| `dickens` 1 MiB, q8 | 545.635 | 526.269 | 0.9645 |
| `mozilla` 1 MiB, q8 | 2,933.660 | 2,811.913 | 0.9585 |
| `dickens` 64 KiB, q11 | 507.478 | 504.580 | 0.9943 |
| `x-ray` 64 KiB, q11 | 294.585 | 292.219 | 0.9920 |

| Deflate control row | Old ms | New ms | New / old |
| --- | ---: | ---: | ---: |
| `dickens` 1 MiB, L1 | 11.342 | 11.462 | 1.0106 |
| `mozilla` 1 MiB, L1 | 10.251 | 10.234 | 0.9984 |
| `dickens` 1 MiB, L6 | 36.000 | 35.674 | 0.9909 |
| `mozilla` 1 MiB, L6 | 22.023 | 22.062 | 1.0018 |
| `dickens` 1 MiB, L9 | 984.901 | 989.967 | 1.0051 |

| Rows | Geomean new / old | Range |
| --- | ---: | ---: |
| Zstd, 12 rows | **0.9859** | 0.9545–1.0101 |
| Zstd L1 / L3 / L7 / L19 | 1.0068 / 0.9631 / 0.9814 / 0.9927 | |
| Brotli, 8 rows | **0.9676** | 0.9493–0.9943 |
| Brotli q5 / q8 / q11 | 0.9561 / 0.9624 / 0.9931 | |
| Deflate control, 5 rows | 1.0014 | 0.9909–1.0106 |

The retention batches do not cost throughput. Brotli gains 3.2% on the
geomean and 3.2%–5.1% at q5 and q8; q11 gains 0.7%. Zstd gains 1.4% on the
geomean, 3.7% at L3 and 1.9% at L7. Its three L1 rows are 0.4%–1.0% slower,
inside the control band but on its slow edge; the cause was not
investigated. The control rows span 0.991–1.011, which is the resolution of
this screen. Nothing here is a formal matrix or a gate.

The Deflate level facade was compared inside one executable:
`encodeLevelReuseAlloc` against `encodeLevelAlloc` at L1 and L6 on
`dickens` 64 KiB and on `dickens` and `mozilla` 1 MiB. The fastest process
of each side is within 1.3% on all six rows. The medians (0.81–0.99) only
reflect how the nine processes of each side split between a fast and a slow
process-stable mode, as the raw samples in `timing-deflate-reuse.json.gz`
show. The level reuse facade is therefore time-neutral; its product is the
allocation count, and the timing gain of the best-block reuse path is in
the [Deflate package](../deflate/hash-scratch-reuse-20261204/README.md).

## Zstd level ladder observation

The L7 and L19 rows returned the same wire size, so every public level was
then run on the frozen inputs (`zstd-level-sweep.txt.gz`: three warm-up
calls and one timed call per row, HEAD probe). The old probe returns the
same wires at L7 and L19, so the retention work did not cause what follows.
It is a property of the default level policy, and no codec source was
changed for this observation.

**Levels 4 to 22 produce one frame.** On all ten 1 MiB inputs and both
64 KiB inputs, every level from 4 to 22 returns the same byte count.
`resolve` gives level 4 and levels 6 and above the same search budget of
96 (level 5 has 128), levels 9 and above add the rep beam search, which
does not change these frames, and the level ladder adds only block-size
candidates.

**Levels 4 and 5 are slower than level 6 and above for that frame.** Their
ladder evaluates a 4 KiB-block candidate that level 6 and above skips
unless its 8 KiB candidate ties or beats the primary. The candidates were
timed separately with the level 7 options (`zstd-block-candidates.txt.gz`):

| Block size | `mozilla` ms | `mozilla` bytes | `dickens` ms | `dickens` bytes | `x-ray` ms | `x-ray` bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 2 KiB | 746.5 | 678,132 | 354.8 | 458,404 | 252.2 | 807,909 |
| 4 KiB | 1,764.4 | 676,056 | 325.2 | 498,575 | 192.2 | 803,118 |
| 8 KiB | 139.5 | 683,314 | 136.7 | 561,124 | 177.7 | 785,882 |
| 16 KiB | 115.1 | 763,880 | 133.4 | 578,033 | 119.8 | 798,149 |
| 32 KiB | 124.8 | 804,001 | 151.9 | 586,489 | 141.0 | 800,641 |
| 64 KiB | 193.7 | 661,963 | 207.5 | 407,007 | 165.3 | 732,996 |
| 128 KiB (primary) | 112.8 | 659,001 | 199.9 | 398,595 | 156.2 | 724,479 |

No block-size candidate beats the primary on these three inputs. On
`mozilla` the 4 KiB candidate takes 1,764 ms, 15.6x the primary, which is
why L4 and L5 take 7.24x the L6 time there (1,850 ms against 256 ms) and
20x on `mozilla` 64 KiB (433 ms against 21 ms). Across the ten 1 MiB
inputs L4 takes 1.07x–7.24x the L6 time. The 8 KiB candidate that L6 and
above evaluate on these inputs adds 68%–124% of the primary's time and
also never wins.

The per-block cost peaks at 4 KiB blocks instead of falling with block
size: the 4 KiB candidate costs 12.7x the 8 KiB candidate on `mozilla`.
That peak was not investigated further.

**Why the block-size candidates lose.** Levels 4 to 22 run the legacy auto
path (`encodeLiteralOnlyFrameAppendWithDictionaryInternalImpl`). For every
block it emits the smallest of three candidates: a history plan, a
block-local match plan and a Huffman-literal block. The history plan
(`incremental_history_match.findPlan`) matches only against earlier blocks,
needs an eight-byte anchor and stops at 128 matches per block. The local
plan (`emitNativeMatchCompressedBlockWithScratch`) receives only the
current block. A large block gets most of its matches from the local plan,
a tiny block can cover most of its bytes with 128 history matches, and a
block of 8–32 KiB gets few from either. That is the U shape of the table:
`dickens` loses 15%–47% against the primary at 2–32 KiB, `x-ray` 8%–12%
and `mozilla` 3%–22%.

**Level 3 beats levels 4 to 22 on four of the twelve inputs.**

| Input | L3 bytes | L4–L22 bytes | L4–L22 / L3 | L3 ms | L4 ms | L6 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `mozilla` 1 MiB | 655,124 | 659,001 | 1.0059 | 60.9 | 1,850.1 | 255.6 |
| `x-ray` 1 MiB | 710,290 | 724,479 | 1.0200 | 73.5 | 356.9 | 333.8 |
| `ooffice` 1 MiB | 586,975 | 590,164 | 1.0054 | 64.7 | 538.3 | 324.0 |
| `mozilla` 64 KiB | 14,896 | 17,137 | 1.1504 | 1.7 | 433.0 | 21.4 |
| `dickens` 1 MiB | 407,587 | 398,595 | 0.9779 | 58.3 | 542.1 | 342.3 |
| `samba` 1 MiB | 331,247 | 330,288 | 0.9971 | 38.9 | 737.4 | 336.8 |
| `xml` 1 MiB | 158,818 | 153,536 | 0.9667 | 27.1 | 429.6 | 322.2 |
| `mr` 1 MiB | 348,053 | 339,383 | 0.9751 | 44.9 | 924.0 | 532.9 |
| `reymont` 1 MiB | 320,038 | 298,046 | 0.9313 | 46.6 | 552.1 | 384.5 |
| `webster` 1 MiB | 317,390 | 308,757 | 0.9728 | 44.7 | 508.9 | 320.3 |
| `nci` 1 MiB | 110,036 | 101,719 | 0.9244 | 22.2 | 1,333.7 | 869.3 |
| `dickens` 64 KiB | 27,477 | 25,948 | 0.9444 | 2.9 | 33.3 | 21.1 |

The default frames of levels 4 to 22 are close to libzstd 1.6.0's level 3
frames on the same inputs: 3.9% smaller on `xml` and 0.0%–7.1% larger on
`dickens`, `mozilla`, `x-ray`, `samba` and `mr`. They are 2.9%–27.1%
larger than libzstd's level 19 frames.

**The opt-in HQ policy is much smaller at the same levels.**
`FrameOptions.hq_auto` ([policy note](../zstd-hq-auto-level-policy.md))
selects the implemented optimal parsers for levels 9 and above. The same
probe ran it on the ten 1 MiB inputs (`zstd-hq-sweep.txt.gz`):

| Input | Default L19 | HQ L9 | HQ L19 | libzstd L19 | HQ L9 / default | HQ L19 / default | HQ L19 / libzstd | Default ms | HQ L9 ms | HQ L19 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `dickens` | 398,595 | 319,244 | 318,192 | 313,515 | 0.8009 | 0.7983 | 1.0149 | 346 | 1,069 | 1,040 |
| `mozilla` | 659,001 | 642,918 | 642,134 | 640,657 | 0.9756 | 0.9744 | 1.0023 | 254 | 738 | 1,127 |
| `x-ray` | 724,479 | 637,496 | 631,263 | 630,299 | 0.8799 | 0.8713 | 1.0015 | 346 | 632 | 640 |
| `samba` | 330,288 | 304,045 | 303,161 | 296,285 | 0.9205 | 0.9179 | 1.0232 | 338 | 823 | 1,216 |
| `xml` | 153,536 | 128,054 | 127,259 | 125,030 | 0.8340 | 0.8289 | 1.0178 | 326 | 878 | 1,219 |
| `mr` | 339,383 | 312,194 | 308,761 | 302,146 | 0.9199 | 0.9098 | 1.0219 | 535 | 1,070 | 2,954 |
| `reymont` | 298,046 | 234,424 | 234,612 | 231,502 | 0.7865 | 0.7872 | 1.0134 | 384 | 1,180 | 1,225 |
| `webster` | 308,757 | 252,489 | 251,942 | 249,773 | 0.8178 | 0.8160 | 1.0087 | 322 | 1,004 | 1,059 |
| `nci` | 101,719 | 72,185 | 70,871 | 70,518 | 0.7097 | 0.6967 | 1.0050 | 868 | 1,715 | 2,198 |
| `ooffice` | 590,164 | 514,664 | 513,046 | 508,020 | 0.8721 | 0.8693 | 1.0099 | 328 | 747 | 776 |
| Geomean | | | | | **0.8484** | **0.8436** | **1.0118** | | 2.49x | 3.21x |

HQ L19 is 15.6% smaller than the default L19 on the geomean (2.6% on
`mozilla`, 30.3% on `nci`) and within 1.2% of libzstd's L19. It takes 3.21x
the default L19 time (1.85x–5.52x), and HQ L9 takes 2.49x for a 15.2%
smaller frame. These are single timed calls per row and are evidence of
size, not of speed.

**The controlled parsers are faster than the default and close in size.**
The same probe ran the controlled `greedy` and `lazy` strategies with the
level 7 options (`zstd-parser-matrix.txt.gz`; one timed call after three
warm-ups). Lazy is the closer of the two:

| Input | Default bytes | Lazy bytes | Lazy / default | Default ms | Lazy ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| `dickens` 64 KiB | 25,948 | 26,463 | 1.0198 | 21.43 | 6.50 |
| `mozilla` 64 KiB | 17,137 | 14,321 | 0.8357 | 21.95 | 3.17 |
| `x-ray` 64 KiB | 50,370 | 46,121 | 0.9156 | 17.31 | 4.36 |
| `samba` 64 KiB | 22,070 | 22,399 | 1.0149 | 20.07 | 4.89 |
| `xml` 64 KiB | 5,078 | 5,060 | 0.9965 | 21.06 | 1.67 |
| `mr` 64 KiB | 16,806 | 17,022 | 1.0129 | 36.16 | 6.84 |
| `reymont` 64 KiB | 18,790 | 18,809 | 1.0010 | 23.82 | 6.41 |
| `webster` 64 KiB | 22,709 | 23,093 | 1.0169 | 22.24 | 4.88 |
| `nci` 64 KiB | 4,728 | 4,461 | 0.9435 | 31.34 | 1.88 |
| `ooffice` 64 KiB | 32,289 | 31,293 | 0.9692 | 21.21 | 4.98 |
| `sao` 64 KiB | 49,174 | 49,107 | 0.9986 | 20.97 | 5.92 |
| `osdb` 64 KiB | 26,916 | 27,014 | 1.0036 | 23.37 | 3.14 |
| `dickens` 1 MiB | 398,595 | 380,419 | 0.9544 | 352.03 | 204.81 |
| `mozilla` 1 MiB | 659,001 | 650,165 | 0.9866 | 256.74 | 72.99 |
| `x-ray` 1 MiB | 724,479 | 694,430 | 0.9585 | 341.11 | 177.58 |
| `samba` 1 MiB | 330,288 | 321,612 | 0.9737 | 338.98 | 82.73 |
| `xml` 1 MiB | 153,536 | 145,797 | 0.9496 | 330.65 | 64.89 |
| `mr` 1 MiB | 339,383 | 344,704 | 1.0157 | 529.80 | 166.47 |
| `reymont` 1 MiB | 298,046 | 290,269 | 0.9739 | 383.35 | 163.28 |
| `webster` 1 MiB | 308,757 | 295,830 | 0.9581 | 315.39 | 133.78 |
| `nci` 1 MiB | 101,719 | 92,304 | 0.9074 | 861.06 | 50.78 |
| `ooffice` 1 MiB | 590,164 | 558,743 | 0.9468 | 326.83 | 151.04 |
| `sao` 1 MiB | 776,202 | 766,454 | 0.9874 | 322.51 | 176.95 |
| `osdb` 1 MiB | 398,723 | 373,245 | 0.9361 | 369.90 | 91.74 |

| Group | Lazy / default size | Rows where lazy is larger | Default / lazy time |
| --- | ---: | ---: | ---: |
| 64 KiB, 12 rows | 0.9758 | 6 of 12, by 0.1%–2.0% | 5.51x |
| 1 MiB, 12 rows | 0.9620 | 1 of 12 (`mr`, 1.6%) | 3.20x |
| Full file, 12 rows | 0.9501 | 1 of 12 (`mr`, 4.4%) | 5.66x |

Greedy is 8.65x, 5.15x and 9.37x faster than the default at the three sizes
but larger on 9 of the 12 64 KiB inputs (geomean 1.0121, up to 11.6% on
`xml`), on 4 of the 12 1 MiB inputs (geomean 0.9966) and on 5 of the 12
full files (geomean 1.0029). The full files, one timed call without
warm-up (`zstd-parser-matrix-full.txt.gz`):

| Input | Default bytes | Lazy bytes | Lazy / default | Default ms | Lazy ms | Greedy ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `dickens` | 3,947,017 | 3,906,664 | 0.9898 | 23,708 | 2,295 | 1,278 |
| `x-ray` | 6,248,438 | 5,961,342 | 0.9541 | 2,505 | 1,439 | 906 |
| `samba` | 5,345,141 | 4,876,064 | 0.9122 | 39,536 | 1,906 | 1,212 |
| `xml` | 691,126 | 610,237 | 0.8830 | 1,399 | 305 | 195 |
| `mr` | 3,559,655 | 3,715,779 | 1.0439 | 7,385 | 1,617 | 863 |
| `reymont` | 1,910,960 | 1,894,696 | 0.9915 | 2,354 | 1,123 | 617 |
| `webster` | 12,343,549 | 12,252,704 | 0.9926 | 20,742 | 6,341 | 3,634 |
| `nci` | 3,202,175 | 2,733,867 | 0.8538 | 83,075 | 1,711 | 1,125 |
| `ooffice` | 3,149,036 | 2,977,262 | 0.9455 | 1,980 | 890 | 534 |
| `sao` | 5,371,595 | 5,288,699 | 0.9846 | 2,259 | 1,320 | 816 |
| `osdb` | 3,834,525 | 3,621,507 | 0.9444 | 3,986 | 1,006 | 682 |
| `mozilla` | 19,079,805 | 17,599,265 | 0.9224 | 153,038 | 5,512 | 3,314 |

The default path is therefore not dominated: its per-block arbitration buys
up to 2% on the small inputs and 4.4% on `mr` for 3x–6x the time.

**The default path has a slow content cliff.** `mozilla.full` (51,220,480
bytes) takes **153,038 ms** at the default L7, 0.33 MiB/s, after 937 ms for
its first 4 MiB, 4.5 MiB/s. The slowdown follows content, not position: the
4 MiB from offset 20 MiB take 47,199 ms and the last 4 MiB 62,772 ms, 50x to
67x the first 4 MiB. `nci.full` takes 83,075 ms, `samba.full` 39,536 ms and
`dickens.full` (10,192,446 bytes) 23,708 ms, 67x its 1 MiB prefix for 9.7x
the bytes.

`perf record` on the `mozilla.full` encode puts 92% of the samples in two
functions, `sequenceLiteralsPayloadSectionLen` (65%) and
`huffman.treeCodeLengthsDenseKnownActive` (26%). They are reached through
`findBestDuplicateMatchIn` and `singleBestSequencePayloadLen` from the
mixed-candidate lookahead (`searchMixedCandidateLookaheadPlans` through
`MixedMatchCandidateCache.candidatesAt`). An instrumented build counts, for
one encode of the middle 4 MiB, 88 searches through `findBestDuplicateMatchIn`
on 128 KiB blocks and **649,093** evaluations of
`singleBestSequencePayloadLen`, each rebuilding the literal histogram and
the Huffman code lengths of a whole block: about 72 µs and 47 s in total.
The same counters read 568 evaluations and no duplicate search for the
first 4 MiB of `mozilla`, and 895 for `dickens` 1 MiB.

This is the repeated entropy planning that the architecture note ranks
first: every duplicate-match candidate that passes the length prune is
priced with a complete literal plan. The [cliff repair](../zstd/default-path-cliff-20261205/README.md)
removed this cause and a second one, the per-block compaction of the one-shot
history buffer, without changing any wire. The raw
rows are in `mozilla-scaling.txt.gz`, `mozilla-slices.txt.gz` and
`perf-mozilla-full.txt.gz`; the probes and scripts are in
`timing-probes.tar.gz`.

Making the HQ policy the default for high levels, or routing levels 4 to 22
through the controlled parsers, would change the default frames of those
levels; the second also trades up to 2% on the small inputs and 4.4% on
`mr` for 3x–6x speed. Both need a decision, and the second needs a decision
on callers that set a working-memory cap for the current default path. The
level 4 and 5 slowdown, the level 3 inversion, the small-block encoding
mode and the slow content cliff are defects of the default path itself.

## Match scratch retention, 2026-12-05

The next Zstd slice removes almost all of what the first slices left. The
same audit on the same 1 MiB input:

| Encoder call | Level | Baseline | First slices | `71b2c967` | With the match scratch retention |
| --- | ---: | ---: | ---: | ---: | ---: |
| `LevelFrameEncoder.encodeScratch` | 1 | 76 | 3 | 3 | **0** |
| `LevelFrameEncoder.encodeScratch` | 3 | 143 | 24 | 24 | **0** |
| `LevelFrameEncoder.encodeScratch` | 7 | 2,818 | 1,078 | 1,062 | **90** |
| `LevelFrameEncoder.encodeScratch` | 19 | 3,093 | 1,391 | 1,375 | **115** |

The `71b2c967` column is the revision before this slice; the
[cliff repair](../zstd/default-path-cliff-20261205/README.md) had removed
the history buffer. The captured wires are byte-identical.

- `NativeBlockEncodeScratch` now owns the full hash tables of the greedy and
  the lazy planner, and `planHashTokens` plans into the retained token
  lists. The match candidate used the allocating planners for every block
  above 32 KiB. The retained planners return the tokens and the statistics
  of the allocating ones.
- The single-sequence emitter's buffers reach the token emitters through a
  parameter, `emitHashTokenSequenceBlockReuseWithSingle`. They are not a
  field of `LargeSequenceScratch`: the parallel codec and its tests walk
  the fields of that struct as lists.
- `SmallHuffmanEmitScratch` retains the four buffers of the Huffman tree
  serialization: the direct tree, the FSE tree, the compressed weights and
  the candidate of each table log.
- The wide-probe match path receives the block scratch instead of building
  a local one for every block.

Timing is neutral in work and noisy in the build. HEAD `71b2c967` against
the change, nine alternating pairs per warm row and three per cold full
file, medians:

| Group | Rows | Geomean new / old | Range |
| --- | ---: | ---: | ---: |
| Level 1, 64 KiB and 1 MiB | 24 | 0.9999 | 0.9835–1.0258 |
| Level 3, 64 KiB and 1 MiB | 24 | 1.0033 | 0.9976–1.0150 |
| Level 7, 64 KiB and 1 MiB | 24 | 0.9847 | 0.9580–1.0258 |
| Level 19, 64 KiB and 1 MiB | 24 | 0.9602 | 0.9000–1.0182 |
| Level 7, full files | 6 | 0.9956 | 0.9835–1.0271 |

The allocation events are far too few to matter for time, so these
differences come from where the hot loops land in the binary. Two rows
stay slower on a repeat: `mr` 1 MiB L7 at 1.019 and `mozilla` full L7 at
1.024, which is 0.976x. On `mr` the change executes 0.5% fewer
instructions and 2.4% more cycles, so no work was added.

The build also exposed a sensitivity that every Zstd encoder timing has to
account for. The first build of this slice was 2%–7% slower at level 3 with
an identical instruction count. `findBest` and `matchAt` of the controlled
search take two thirds of the level 3 time, and they run about 5% faster
when their function starts are 32-byte aligned than at 16 or 48 bytes.
Adding four unused list fields moved them; adding the same bytes as
undefined padding did not. Zig 0.16 has no function-alignment option, so
the wrapper `emitHashMatchCompressedBlockWithSequenceScratch` is `noinline`,
which happens to keep the two functions on their 32-byte boundary.
`alignment-variants.txt` holds the addresses and times of the variants.
Any change emitted before these functions can move level 3 by a few
percent in either direction.

Two reference tests were added. `Zstd retained match planners match the
allocating planners` compares the tokens and the statistics of the three
planners on generated blocks of 16 KiB to 128 KiB. `Zstd level encoder's
warmed call keeps its allocation events bounded` denies every allocation of
a warmed level 1 and level 3 call and keeps levels 7 and 19 below 128
events. Focused ReleaseSafe suites pass: memory, mixed, duplicate, legacy
auto, history, requested, retains, parallel, ladder, level encoder, stack,
Huffman, sequence, wide, beam, cost cache and the two new tests.

The full gate on `5d3d33e8` (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe --summary all`, 07:10–10:03) passed: **426/426
steps, 6150/6152 tests, 2 skipped, exit 0**, two tests more than the gate
on `01f855c8`. The log carries the two known `failed command` noise lines.

## What remains

- Zstd levels 7 and 19 keep 90 and 115 events per warmed MiB: the
  multi-sequence table-plan emitters, which still build their plans in
  local lists, and the literal section of the largest blocks.
- Brotli keeps the long tail of the meta-block candidate evaluation: the
  adaptive literal split, the command and distance split search, the
  distance parameter alternative and the entropy models allocate per policy;
  q5 keeps 76 events per MiB and q11 24,326.
- The retained buffers join each codec's requested-heap ledger, so a cap
  below the retained capacity is refused before any byte changes.
