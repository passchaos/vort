# Deflate reusable encoder retains the full hash tables, 2026-12-04

This increment closes the prepared-matcher gap scoped on 2026-12-04 for the
two parsers the fast and default Deflate levels use. It is a functionality
increment with a measured throughput effect on the reusable path; the one-shot
path, every wire and every public error contract are unchanged. The first
part covers the fixed wire; the [second part](#best-block-and-wrapped-paths-2026-12-04)
extends the reuse to the best-block path and to the zlib and gzip wrappers.

## Gap

`RawDeflateEncoder` kept only an allocator and delegated every call to a
one-shot function. `planTokensAlloc` sends the fast levels (`.hash` parser)
through `hashGreedyPlanAutoAlloc` and the default level (`.lazy` parser)
through `lazyGreedyPlanAlloc`; above the tiny limits both allocate a 32 Ki
head table, clear it, allocate a predecessor table and free both before the
tokens are written. LZ77 already retained scratch for the tiny, dictionary and
optimal parsers, so the gap was these two planners.

## Change

Commits `ee09422d` and `000e5475`:

- `HashGreedyScratch` (i32 tables) with `hashGreedyPlanAutoScratchReuse`, the
  counterpart of `hashGreedyPlanAutoAlloc`: the ring specialization, the i32
  position bound and the head clear match the allocating planner; inputs beyond
  the bound fall back to it and copy the tokens.
- `LazyHashGreedyScratch` (u32 tables) with `hashLazyGreedyPlanScratchReuse`,
  the counterpart of `lazyGreedyPlanAlloc`: the same scan, tiny and full-table
  dispatch; the hash4-chain variant and inputs beyond the u32 bound fall back.
- `hashGreedyPlanWithTablesReuse` gains a `comptime ring` parameter so the
  shared loop serves the windowed predecessor layout; its two existing callers
  pass `false` and keep their specialization.
- `planTokensScratchReuse` routes the default-strategy hash and lazy parsers
  through the scratches and copies tokens for every other planner, so the
  dispatch, the scan and tiny thresholds and the tokens are unchanged.
- `encodeRawFixedWithOptionsScratchReuse` and
  `RawDeflateEncoder.encodeFixedWithOptionsReuseAlloc` keep the tables and the
  token capacity across calls and allocate only the output. A requested total
  working memory took the budgeted one-shot path until `reusableHash`
  (commit `1658f05c`) taught the ledger to adopt the retained capacity.
- `encodeRawFixedWithOptionsScratchReuseAppend` and
  `RawDeflateEncoder.encodeFixedWithOptionsReuseAppend` (commit `5e89333a`)
  let the BitWriter append directly to a caller-owned output list, so a caller
  that retains the tokens, the tables and the output capacity allocates nothing
  on a warmed call. On failure the pre-call prefix is retained.
- `encode_total_budget.reusableHash` (commit `1658f05c`) adopts the retained
  table and token capacity into the requested-heap ledger once per call, so a
  budgeted call also reuses the scratch instead of returning to the one-shot
  path. A cap below the warmed capacity is refused before any retained byte
  changes.

## Contracts

| Test | Debug | ReleaseSafe |
| --- | --- | --- |
| Both scratches match their allocating planner's tokens and stats across ring and non-ring inputs, both anchors and no window | pass | pass |
| A warmed scratch plans a second input with every later allocation and growth denied | pass | pass |
| The fixed wire equals the one-shot encoder across empty, scan, tiny, full hash and windowed inputs for both parsers | pass | pass |
| The reusable encoder matches the one-shot wire over repeated inputs and keeps its capacity through a budgeted call | pass | pass |
| The append form matches the one-shot wire and plans and writes a second input with every later allocation and growth denied | pass | pass |
| For each facade, wire and form: the adopted capacity is the ledger floor, the profile peak equals the counting allocator peak, the exact peak is accepted, a lower cap is refused with the prefix and the retained capacity intact, and an outer lease is inherited | pass | pass |

All 113 lz77 tests and 856 of 858 deflate tests pass in ReleaseSafe; the two
failures are the CRC dispatch linkage tests that a direct `zig test` does not
link kernel objects for. The gate started on `5e89333a` was superseded by
the gate on `fea83fd8`, which passed with 426/426 steps, 6135/6137 tests and
2 skipped (`full-gate-fea83fd8.log.gz`).

## Throughput effect

A temporary in-process benchmark interleaved the one-shot and reuse fixed
encoders on the same input in ReleaseFast, three warmup rounds and 60 (64 KiB)
or 10 (1 MiB) measured rounds each. It is a quick screen on a development host,
not the allocating-preset matrix.

| Input | Parser | One-shot | Reuse | Reuse / one-shot |
| --- | --- | ---: | ---: | ---: |
| 64 KiB | hash, fast levels | 1.753 ms | 1.438 ms | **0.820** |
| 64 KiB | lazy, default level | 1.969 ms | 1.640 ms | **0.833** |
| 1 MiB | hash | 23.16 ms | 19.13 ms | **0.826** |
| 1 MiB | lazy | 31.48 ms | 26.79 ms | **0.851** |

The reusable path is 17–18% faster at both sizes because it no longer pays
the table allocation, the head clear's allocation churn and the token list
growth on every call. The one-shot facades are unchanged; the 64 KiB
allocating-preset rows of the encode matrix will not move until the one-shot
path is routed through a retained workspace as well.

## Best-block and wrapped paths, 2026-12-04

The reusable encoder above only served the fixed-block wire. The level
facades take the best-block path, and the zlib and gzip wrappers had no reuse
methods, so a caller holding a `RawDeflateEncoder` still allocated the tables
and the token list on every `encodeLevel*` call.

### Change

- `b84a28ef`: `encodeRawBestWithOptionsScratchReuse` and
  `RawDeflateEncoder.encodeBestWithOptionsReuseAlloc` /
  `encodeLevelReuseAlloc`. The best-block path the default lazy level takes
  plans through the retained tables and token capacity.
- `f3637ab6`: `hashGreedyPlanWithTablesReuse` takes a comptime token observer,
  so the one-pass statistics path of the fastest level derives its frequencies
  while the plan appends into the caller's token list
  (`hashGreedyPlanAutoScratchReuseObserved`).
- `9b717b4b`: the lazy-head u16 tables only halve the one-shot table footprint
  and do not change the plan, so 24–64 KiB high-entropy inputs also plan on
  the retained full tables instead of falling back to the allocating planner.
- `5b50d887`: the best-block dispatch writes into a caller-provided
  `BitWriter` (`writeBestStreamScratchReuse`), so one helper serves the raw,
  zlib and gzip frames. New entry points:
  `encodeRawBestWithOptionsScratchReuseAppend`,
  `encodeZlibBestWithOptionsScratchReuse` and its append form, and
  `encodeGzipBestWithHeaderScratchReuse` and its append form.
- `RawDeflateEncoder`, `ZlibEncoder` and `GzipEncoder` retain the hash tables
  and the token capacity and expose best and level reuse methods in
  allocating and append form. A warmed level encode of the fastest or the
  default level appends with no allocation behind a caller prefix; a failed
  cold call keeps the prefix.
- `a4359916`: `encodeZlibFixedWithOptionsScratchReuse` and
  `encodeGzipFixedWithHeaderScratchReuse` with their append forms serve the
  fixed wire through the shared `writeFixedStreamScratchReuse`, which the raw
  fixed forms also use.
- `1658f05c`: the reuse methods of the three facades enter the requested-heap
  ledger through `reusableHash` when a total working memory or a memory
  profile is requested. The retained capacity is adopted once, growth goes
  through the lease, and the capacities return to the caller when the
  operation closes.

### Contracts

| Test | Debug | ReleaseSafe |
| --- | --- | --- |
| The best wire equals the allocating best encoder for the default level and the fastest level across scan, tiny, full-table ring and lazy-head regimes | pass | pass |
| A warmed one-pass statistics plan runs with every later allocation and growth denied in both predecessor-table regimes | pass | pass |
| The lazy-head one-shot planner matches the full-table planner on 120 random 24–64 KiB high-entropy inputs and four option sets | pass | pass |
| The raw best append form matches the one-shot level wire and allocates nothing once warmed behind a prefix, for levels 1 and 6 | pass | pass |
| Zlib and gzip fixed reuse encoders match the one-shot fixed wire for the hash and lazy parsers across every planner regime, and a warmed append runs with every later allocation and growth denied | pass | pass |
| Raw, zlib and gzip reuse encoders match the one-shot level wire for levels 0, 1, 2, 6 and 9 across scan, tiny, lazy-head, stored and refined regimes, in allocating and append form | pass | pass |
| Warmed zlib and gzip append forms allocate nothing behind a prefix; a cold call that cannot allocate fails and keeps the prefix | pass | pass |
| A requested total working memory reproduces the budgeted one-shot wire and leaves the warmed capacity unchanged | pass | pass |

### Throughput effect

The same temporary in-process screen interleaved the one-shot and reuse best
encoders in ReleaseFast with alternating order, three warm-up rounds and 80
(48 KiB and 64 KiB) or 10 (1 MiB) measured rounds per variant. The table
reports the median of three runs on a development host while a full gate was
running on other cores; it is a screen, not the allocating-preset matrix.

| Input | Level | One-shot | Reuse | Reuse / one-shot |
| --- | ---: | ---: | ---: | ---: |
| 48 KiB, lazy-head regime | 1 | 0.091 ms | 0.067 ms | **0.734** |
| 48 KiB | 6 | 0.280 ms | 0.186 ms | **0.666** |
| 64 KiB | 1 | 0.200 ms | 0.090 ms | **0.448** |
| 64 KiB | 6 | 0.299 ms | 0.191 ms | **0.636** |
| 1 MiB | 1 | 0.570 ms | 0.415 ms | **0.728** |
| 1 MiB | 6 | 2.866 ms | 1.716 ms | **0.601** |

The reusable best path is 27–55% faster for the fastest level and 33–40%
faster for the default level. The 64 KiB level-1 row is the widest because the
one-shot planner allocates and clears the full i32 tables there, while the
48 KiB row takes the smaller lazy-head u16 tables.

## Split paths, 2026-12-04

The split encoders plan every block with a window of history ahead of the
chunk, and each of those plans allocated and cleared the hash tables. The
fixed-size split wire paid that once per block; the adaptive split search
scores several candidate splits per horizon, so it paid it dozens of times
per emitted block.

### Change

- `8d152015`: `writeBestSplitBlocksScratchReuse` plans each block through the
  retained tables into the token list and trims the chunk tokens into a
  second retained list (`split_history.trimPlanToSuffixRetained`). The tiny
  hash regime, which the tail block of a split usually takes, plans through
  a `TinyGreedyScratch` embedded in `HashGreedyScratch`, so
  `planTokensScratchReuse` now covers both hash regimes. The split methods
  of the three facades use the scratch and enter the ledger through
  `reusableHash`.
- `5bc5241b`: a `SplitPlanner` carries the planning workspace through the
  adaptive block-length choosers and scorers. The one-shot entry points pass
  a planner that owns only its last plan and allocate exactly as before; the
  facades pass their retained lists, so the one-shot candidate, the search
  and the emitted blocks all plan on the retained tables.
- `66a3a84d`: `planTokensWithDictionaryScratchReuse` routes the hash and lazy
  dictionary planners through a retained `DictionaryGreedyScratch`, so the
  best-block wire with a preset dictionary also plans on retained tables in
  the raw and zlib facades. The dictionary scratch reports heap capacity only,
  like the other scratches.

### Contracts

| Test | Debug | ReleaseSafe |
| --- | --- | --- |
| The split wire equals the one-shot split encoders for levels 1, 2, 6 and 9 across tiny, window-sized and whole-input blocks, with and without a preset dictionary, for raw, zlib and gzip | pass | pass |
| A warmed split plans a second input with every later allocation and growth denied for both parsers | pass | pass |
| The adaptive wire equals the one-shot adaptive split encoders for levels 1, 2, 6 and 9 with and without a preset dictionary, including the skipped search and the stored fast path | pass | pass |
| A warmed adaptive search and emission runs with every later allocation and growth denied for both parsers and selects the same blocks as a one-shot planner | pass | pass |
| The ledger contracts cover the split, adaptive and dictionary wires: adopted capacity, exact peak, refusal below it and an inherited lease | pass | pass |
| The dictionary best wire equals the one-shot encoders for levels 1, 2, 6 and 9 with short, window-sized and empty dictionaries, and a warmed dictionary plan runs with allocations denied for both parsers | pass | pass |

### Throughput effect

The same screen on a 1 MiB input (ReleaseFast, alternating order, median of
three runs on a development host while a full gate was running on other
cores):

| Wire | Level | One-shot | Reuse | Reuse / one-shot |
| --- | ---: | ---: | ---: | ---: |
| Fixed 32 KiB split | 1 | 6.585 ms | 2.111 ms | **0.320** |
| Fixed 32 KiB split | 6 | 10.157 ms | 5.189 ms | **0.511** |
| Adaptive 8–32 KiB | 1 | 21.798 ms | 6.910 ms | **0.317** |
| Adaptive 8–32 KiB | 6 | 40.041 ms | 20.296 ms | **0.507** |

The reusable split paths are about 3.2x faster for the fastest level and
about 2x faster for the default level, because a block no longer pays the
table allocation and the head clear.

The full gate on `d46125cd`, which carries the split, adaptive split and
dictionary commits, passed with 426/426 steps, 6141/6143 tests and 2 skipped
(`full-gate-d46125cd.log.gz`).

## Next

- Extend the reuse to the fixed and dynamic split wires and the zlib frame
  encoder backends, which still plan through the one-shot path.
- The level reuse facades take no options, so they carry no budget; a caller
  who needs the ledger uses the best or fixed reuse methods with options.
- The one-shot level facades allocate by contract; the allocating-preset rows
  of the encode matrix will not move until a caller holds a reusable encoder,
  so the matrix should add warmed reusable rows next to them.
- Zstd `LevelFrameEncoder` and Brotli `PlannedStreamEncoder` retain some
  match-finder and token scratch and carry requested-heap ledgers, but a
  warmed 1 MiB encode still makes 52 to 2,202 allocation events on the Zstd
  side and 417 to 24,588 on the Brotli side, depending on the level. The
  encode ledger records the sites; the same retention work applies there.
