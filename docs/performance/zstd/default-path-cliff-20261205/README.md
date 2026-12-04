# Zstd default path slow content cliff, 2026-12-05

The [level ladder observation](../../reusable-encoder-allocations-20261204/README.md#the-default-path-has-a-slow-content-cliff)
found that the default Zstd levels 4 to 22 slow down by 50x or more on parts
of `mozilla`: the middle 4 MiB took 47 s where the first 4 MiB took 0.94 s,
and `mozilla.full` took 153 s. This increment removes the two causes. It
changes no wire byte: every row below returned the same frame before and
after.

## Causes

**Every duplicate-match candidate was priced with a complete literal plan.**
The mixed-candidate lookahead searches for duplicate matches at each
position it visits. Blocks of at most 65,535 bytes use the duplicate index;
longer blocks, which are the 128 KiB blocks of every large input and every
exact 64 KiB block, fell back to `findBestDuplicateMatchIn`, whose search
calls `singleBestSequencePayloadLen` for each candidate that passes the
length prune. That call rebuilds the literal histogram and the Huffman code
lengths of the whole block. One encode of the middle 4 MiB of `mozilla` ran
88 such searches and 649,093 evaluations, about 72 µs each.

**The one-shot frame history compacted its buffer after every block.**
`incremental_history.Rolling` copies each completed block into its own
buffer and then moves the retained window to the front with a byte-wise
`copyForwards`. The window is 8 MiB, so the move costs the whole window per
block. The level ladder's 8 KiB block candidate turns a 49 MiB input into
6,290 blocks, about 40 GiB of byte copies for one encode. After the first
fix this loop held 62% of the `mozilla.full` profile.

## Change

- `MixedMatchCandidateCache` now owns a winner cost cache for a block that
  is too long for the duplicate index. It is the same
  `winner_literal_cost` cache in prune mode that the multi-duplicate path
  already uses: the literal histogram is updated incrementally between
  candidates, the Huffman tree length is cached by code lengths, and a
  candidate is skipped only when a lower bound on its literal cost already
  loses to the incumbent. The global duplicate search runs through
  `findBestDuplicateMatchHashedWithAnchors` with that cache, and the cursor
  candidate asks the cache's exact inner query.
- `Rolling` has a borrowed mode. The one-shot frame encoder lends it the
  whole input; completed blocks are indexed where they lie and the view
  borrows the newest window of the input. The incremental encoder keeps
  the copying mode, because its blocks arrive one at a time.

The one-shot path also stops allocating the history buffer of up to 8 MiB.

## Results

Default level 7 through `LevelFrameEncoder.encodeScratch`, ReleaseFast for
`skylake+pku+sgx`, logical CPU 15, old `0f38707c` against the change. The
large rows are single cold encodes with three alternating pairs per row;
the 64 KiB and 1 MiB control rows are warm with five pairs. Medians are
shown, and a ratio below 1 means the new code is faster.

| Row | Bytes | Old ms | New ms | New / old | Old MiB/s | New MiB/s |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `mozilla` middle 4 MiB | 4,194,304 | 47,792.2 | 1,834.4 | **0.0384** | 0.09 | 2.29 |
| `mozilla` last 4 MiB | 4,194,304 | 62,831.9 | 3,140.1 | **0.0500** | 0.07 | 1.34 |
| `dickens` full | 10,192,446 | 23,488.4 | 3,757.1 | **0.1600** | 0.41 | 2.59 |
| `nci` full | 33,553,445 | 82,930.9 | 14,282.5 | **0.1722** | 0.39 | 2.24 |
| `mozilla` full | 51,220,480 | 153,014.3 | 27,220.2 | **0.1779** | 0.32 | 1.80 |
| `samba` full | 21,606,400 | 39,555.1 | 11,016.4 | **0.2785** | 0.52 | 1.87 |
| `webster` full | 41,458,703 | 20,728.7 | 12,597.4 | **0.6077** | 1.91 | 3.14 |
| `osdb` full | 10,085,684 | 3,983.6 | 3,566.1 | 0.8952 | 2.38 | 2.66 |
| `mr` full | 9,970,564 | 7,376.8 | 6,875.4 | 0.9320 | 1.27 | 1.36 |
| `xml` full | 5,345,280 | 1,402.5 | 1,382.5 | 0.9857 | 3.60 | 3.65 |
| `reymont` full | 6,627,202 | 2,369.1 | 2,352.1 | 0.9928 | 2.64 | 2.66 |
| `x-ray` full | 8,474,240 | 2,491.6 | 2,480.8 | 0.9957 | 3.21 | 3.23 |
| `ooffice` full | 6,152,192 | 1,985.4 | 1,980.8 | 0.9977 | 2.93 | 2.93 |
| `sao` full | 7,251,944 | 2,258.5 | 2,259.7 | 1.0005 | 3.03 | 3.03 |

The two slow slices are **26.0x and 20.0x faster**. The five slow full files
are 1.6x–6.3x faster, and the geomean of the fourteen large rows is
**0.3796**. The seven full files that were never slow stay within 1.5%.

| Control group | Rows | Geomean new / old | Range |
| --- | ---: | ---: | ---: |
| 64 KiB, warm | 12 | 0.9922 | 0.9011–1.0210 |
| 1 MiB, warm | 12 | 0.9520 | 0.6106–1.0160 |

The widest control ratios are sampling spread on 20 ms rows. Fifteen more
alternating pairs on the 64 KiB group (`control-64k-15pairs.txt`) give a
geomean of **0.9916** with a range of 0.9067–1.0064, and the 1 MiB group
improves through `nci` (0.6106), `xml` (0.9608) and `ooffice` (0.9642),
whose 128 KiB blocks take the cached search. No control row is below 0.98x.

After the change the `mozilla.full` profile is the ordinary work of the
default path: 25% in the lazy hash planner, 14% in the four-byte optimal
planner, 13% in Huffman code lengths and streams. The remaining 27 s for
49 MiB is the cost of pricing several candidate parsers per block, which is
the level ladder decision described in the observation.

## Validation

Two reference tests were added:

- `zstd mixed duplicate candidates with the cost cache match the uncached
  search` compares the cached search with the uncached one at every
  sampled position of twelve generated blocks (near-duplicate records,
  low-entropy text, a noisy period and sparse repeats at 65,537, 100,000
  and 131,072 bytes), for the global candidate, the cursor candidate and
  the whole candidate list. A tracked cache checks that the content
  exercises the pruning: more than 10,000 priced queries, more than 1,000
  rejected candidates, no wrong rejection and no bound violation.
- `Zstd incremental rolling history borrowed input matches the copied
  window` feeds the same random blocks to a copying and a borrowed history
  for six window lengths and compares the counters, the view and the
  history plan after every block.

Focused ReleaseSafe suites pass: memory (35), mixed (53), duplicate (64),
cursor (17), legacy auto (30), history (112), requested (56), retains (58),
parallel (115), ladder (27), level encoder (28) and stack (23).

The full gate on `01f855c8` (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe --summary all`, 01:55–04:40) passed: **426/426
steps, 6148/6150 tests, 2 skipped, exit 0**, two tests more than the gate
on `6b11758f`. The log carries the two known `failed command` noise lines;
the Build Summary is authoritative.

## Artifacts

`cliff-ab.json.gz` holds every sample of the table. The two profile
summaries are `perf-mozilla-full-before.txt` and
`perf-mozilla-full-after.txt`. The probes are the Zstd probe of
`timing-probes.tar.gz` in the observation package, built at `0f38707c`
(old) and with this change (new).
