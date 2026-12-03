# Deflate reusable encoder retains the full hash tables, 2026-12-04

This increment closes the prepared-matcher gap scoped on 2026-12-04 for the
two parsers the fast and default Deflate levels use. It is a functionality
increment with a measured throughput effect on the reusable path; the one-shot
path, every wire and every public error contract are unchanged.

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
  working memory still takes the budgeted one-shot path, whose ledger does
  not yet describe retained scratch.
- `encodeRawFixedWithOptionsScratchReuseAppend` and
  `RawDeflateEncoder.encodeFixedWithOptionsReuseAppend` (commit `5e89333a`)
  let the BitWriter append directly to a caller-owned output list, so a caller
  that retains the tokens, the tables and the output capacity allocates nothing
  on a warmed call. On failure the pre-call prefix is retained.

## Contracts

| Test | Debug | ReleaseSafe |
| --- | --- | --- |
| Both scratches match their allocating planner's tokens and stats across ring and non-ring inputs, both anchors and no window | pass | pass |
| A warmed scratch plans a second input with every later allocation and growth denied | pass | pass |
| The fixed wire equals the one-shot encoder across empty, scan, tiny, full hash and windowed inputs for both parsers | pass | pass |
| The reusable encoder matches the one-shot wire over repeated inputs and keeps its capacity through a budgeted call | pass | pass |
| The append form matches the one-shot wire and plans and writes a second input with every later allocation and growth denied | pass | pass |

All 113 lz77 tests and 856 of 858 deflate tests pass in ReleaseSafe; the two
failures are the CRC dispatch linkage tests that a direct `zig test` does not
link kernel objects for. The full gate on `5e89333a` is recorded in the
ledger when it completes.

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

## Next

- Route the one-shot `encodeRawFixedWithOptionsAlloc` and the level facades
  through a caller-passed workspace so the allocating rows benefit too, or
  document that callers must hold a `RawDeflateEncoder`.
- Teach the requested-heap ledger to charge the retained capacity once so a
  budgeted call can also reuse the scratch.
- Extend the reuse to the dynamic-Huffman and level facades, which still plan
  through the one-shot path.
