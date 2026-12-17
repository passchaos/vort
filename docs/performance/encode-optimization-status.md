# Encoder optimization status

## 2026-12-05 Brotli quality 1 gains the general writer

The [q1 repair](level-ladders-20261205/README.md#brotli-quality-1-gains-the-general-writer)
lets q1 continue to the general writer candidates after its two-pass
candidate. q0 and q1 share one fragment parser, but q0's one-pass writer
refuses blocks with four-byte copies and falls through to the general
writer, while q1 stopped at the two-pass writer, which loses to the general
writer on every Silesia input. On the 36 frozen rows q1 now returns
**7.5% smaller** streams (geomean 0.9250) and never a larger one. q1
exceeded q0 on fourteen rows before, by up to 14.3%; it now exceeds q0 on
one, `mr` at 64 KiB, by 1.4%, because its parser keeps a six-byte anchor on
text where q0 keeps five. The general writer doubles the instructions of a
q1 block (geomean 1.9985x); q1 takes about 27 ms per MiB, between q0 and q2.

The repair leaves q1 and q2 unordered: q1 is smaller on `dickens` and `nci`
at 1 MiB, q2 on the other ten inputs and on most 64 KiB inputs. q2 and q3
also stop at dedicated writers; adding the general writer to them gains
0.1%–5.1% at q2 and up to 0.4% at q3 for 1.3x–1.9x the time and was not
adopted. The ladder contract keeps q1 within one percent of q0. The full
gate on `dfc685d1` passed with 426/426 steps, 6152/6154 tests and 2 skipped.

Encoder work is parked from here: the user set decoder functionality and
performance first, with the goal of surpassing the reference decoders.

## 2026-12-05 Brotli qualities 8 to 11 no longer exceed quality 7

The [Brotli ladder repair](level-ladders-20261205/README.md#brotli-qualities-8-to-11-never-exceed-quality-7)
fixes the cause of the q8–q11 losses on binary inputs. From q8 on the
enhanced meta-block candidate used the adaptive literal split in place of
the plain literal candidate without a comparison, and at q10 and q11 the
joint context plan built on it took its place as well. The candidate is now
encoded in up to three forms and the smallest is kept. On the frozen inputs
q8 to q11 return **2.0%–2.7% smaller** streams on the geomean and never a
larger one; `x-ray` q8 drops from 657,732 to 620,315 bytes and `mr` q8 from
321,931 to 297,262. The repair costs about **7% more instructions at q8 and
q9** and 1% at q10 and q11, because each additional form encodes a whole
meta-block; the forms share one command stream, so sharing the command and
distance preparation between them is the next step.

Two Brotli ladder defects remain. q11 exceeds q10 by 0.26%–1.4% because q10
plans on 64 KiB stream blocks with the entropy split and q11 on 32 KiB
blocks; planning q11 on 64 KiB blocks makes it match q10 but takes 1.04x to
5.6x longer, so that change was measured and dropped. q1 exceeds q0 by up to
14.2% on binary inputs. A new contract keeps q8 to q11 within q7 on
generated inputs. The full gate on `22cd3959` passed with 426/426 steps,
6152/6154 tests and 2 skipped.

## 2026-12-05 Deflate levels 2 and 3 select dynamic blocks

The [Deflate ladder repair](level-ladders-20261205/README.md#deflate-levels-2-and-3-select-dynamic-blocks)
lets levels 2 and 3 build dynamic Huffman blocks as level 1 does. They had
kept the stored-or-fixed selection of the fast preset and returned 3.6% to
25.9% larger frames than level 1. On the 36 frozen rows the two levels now
return **14.4% smaller** frames in **19% less time**; no row is larger or
slower. The change is two option values, the parsers are unchanged, and the
default frames of levels 2 and 3 change.

A new contract keeps levels 2 and 3 within level 1 and level 4 within level
3 on generated inputs. Three smaller defects remain in the Deflate ladder:
level 5 is up to 1.6% larger than level 4 on `mr`, levels 8 and 9 return one
frame, and levels 8 and 9 take 13x to 102x the level 6 time. The full gate
on `50ab702f` passed with 426/426 steps, 6151/6153 tests and 2 skipped.

## 2026-12-05 Zstd match scratch retention

The [match scratch retention](reusable-encoder-allocations-20261204/README.md#match-scratch-retention-2026-12-05)
removes almost all allocation events of the warmed Zstd level encoder with
byte-identical wires: level 1 and level 3 allocate nothing (from 3 and 24),
level 7 drops from 1,062 to **90** and level 19 from 1,375 to **115**. The
block scratch owns the greedy and lazy planners' hash tables, the
single-sequence emitter's buffers reach the token emitters through a
parameter, and the Huffman tree serialization keeps its four buffers.

Timing is neutral in work: level 1 0.9999, level 3 1.0033, level 7 0.9847
and level 19 0.9602 on the warm rows. Two rows stay slower on a repeat,
`mr` 1 MiB L7 at 1.019 and `mozilla` full L7 at 1.024 (0.976x), with fewer
instructions and more cycles.

The build exposed a sensitivity that every Zstd encoder timing has to
account for. `findBest` and `matchAt` of the controlled search take two
thirds of the level 3 time and run about 5% faster when their function
starts are 32-byte aligned. The first build of this slice moved them to a
16-byte boundary and was 2%–7% slower at level 3 with an identical
instruction count; four unused list fields reproduce it and the same bytes
of undefined padding do not. Zig 0.16 has no function-alignment option. The
landed build keeps the 32-byte boundary through the `noinline` wrapper
`emitHashMatchCompressedBlockWithSequenceScratch`; the variants are in
`alignment-variants.txt` of the package. Making these loops insensitive to
their alignment is the next structural item, because any change emitted
before them moves level 3 by a few percent in either direction.

Two reference tests compare the retained planners with the allocating ones
and bound the allocation events of a warmed call. The full gate on
`5d3d33e8` passed with 426/426 steps, 6150/6152 tests and 2 skipped.

## 2026-12-05 Zstd default path slow content cliff repaired

The [cliff repair](zstd/default-path-cliff-20261205/README.md) removes the
two causes of the slow content reported in the next entry and changes no
wire byte.

- The mixed-candidate lookahead priced every duplicate-match candidate of a
  block too long for the duplicate index with a complete literal plan of
  the block. The candidate cache now owns the winner cost cache in prune
  mode that the multi-duplicate path already used, and the global and the
  cursor search ask it.
- The one-shot frame history copied every completed block into its buffer
  and moved the 8 MiB window to the front after each block, about 40 GiB of
  byte copies for `mozilla.full`. The one-shot encoder now lends its input
  to the rolling history, which also removes the history buffer of up to
  8 MiB from the one-shot path.

At the default level 7 the middle and the last 4 MiB of `mozilla` encode
**26.0x and 20.0x faster**; the `dickens`, `nci`, `mozilla`, `samba` and
`webster` full files 1.6x–6.3x; the geomean of fourteen large rows is
**0.3796**. The warm 64 KiB and 1 MiB control rows have geomeans 0.9922 and
0.9520, and no row is below 0.98x. Two reference tests compare the cached
search with the uncached one on generated blocks that exercise the pruning,
and the borrowed history with the copying one. The full gate on `01f855c8`
passed with 426/426 steps, 6148/6150 tests and 2 skipped.

The same sweep of the other two ladders is in
[level-ladders-20261205](level-ladders-20261205/README.md). Deflate levels 2
and 3 are 3.6%–25.9% larger than level 1 because they never select a dynamic
Huffman block, and levels 8 and 9 return one frame. Brotli q1 is larger than
q0 on two inputs, q8 to q11 are larger than q7 on two inputs, and q11 is
larger than q10 on all six. These repairs change default frames and wait
for the ladder decision together with Zstd.

## 2026-12-05 Retention batches timed, Zstd level ladder defects recorded

The [timing follow-up](reusable-encoder-allocations-20261204/README.md#throughput-of-the-retention-batches)
measures the Zstd and Brotli retention batches on the quiet machine: the
same public calls built in ReleaseFast at `ffad89b2` and at `1b70bb34`,
nine alternating process pairs per row on one pinned CPU, frozen Silesia
prefixes, and the unchanged Deflate one-shot facade as the control. Every
row returns the same wire on both sides. New / old time has geomean
**0.9676** for Brotli (q5 0.9561, q8 0.9624, q11 0.9931) and **0.9859**
for Zstd (L1 1.0068, L3 0.9631, L7 0.9814, L19 0.9927); the control spans
0.9909–1.0106. The batches therefore cost no throughput and gain 1%–5% at
the mid levels. The Deflate level reuse facade is time-neutral against the
one-shot facade; its product is the allocation count.

The timing rows exposed three defects of the default Zstd level policy,
recorded in the same package
([observation](reusable-encoder-allocations-20261204/README.md#zstd-level-ladder-observation));
none comes from the retention work and no codec source changed for them.

- Levels 4 to 22 return the same frame on all twelve inputs tried: ten
  1 MiB Silesia prefixes and two 64 KiB prefixes. The resolver gives level
  4 and levels 6 and above one search budget, and the ladder adds only
  block-size candidates.
- Levels 4 and 5 are slower than level 6 and above for that frame, because
  they evaluate a 4 KiB-block candidate that the higher levels skip: 1.07x
  to 7.24x the L6 time on the 1 MiB inputs and 20x on `mozilla` 64 KiB.
- Level 3 returns a smaller frame than levels 4 to 22 on four of the
  twelve inputs, by 0.5%–2.0% on three 1 MiB inputs and 15.0% on
  `mozilla` 64 KiB.

The default frames of levels 4 to 22 are within 3.9% of libzstd 1.6.0's
level 3 frames and 2.9%–27.1% larger than its level 19 frames. The opt-in
`hq_auto` policy is a different matter: on the ten 1 MiB inputs HQ L19 is
**15.6% smaller** than the default L19 (geomean 0.8436) and within 1.2% of
libzstd's L19, at 3.21x the default L19 time; HQ L9 is 15.2% smaller at
2.49x. Making it the default for high levels changes fourteen default
frames and the memory expectations of capped callers, so it is a decision
to take deliberately.

Two further findings came from the same probe.

- **The default path is not the best parser it already has.** Levels 4 to
  22 run the legacy auto path, which prices three candidates per block: a
  history plan capped at 128 matches per block, a plan that sees only the
  current block, and Huffman literals. That split is why blocks of 2–32 KiB
  lose 15%–47% against the primary on `dickens`. The controlled `lazy`
  parser with the level 7 budget returns geomean **0.9501** of the default
  frame on the twelve full files (larger only on `mr`, by 4.4%), **0.9620**
  on the twelve 1 MiB inputs (larger only on `mr`, by 1.6%) and **0.9758**
  on the twelve 64 KiB inputs (larger on six, by 0.1%–2.0%), in **5.66x**,
  **3.20x** and **5.51x** less time. Controlled `greedy` is 5.15x–9.37x
  faster but larger on nine of the twelve 64 KiB inputs. Routing the
  default levels through these parsers trades up to 2% on small inputs for
  the speed and changes every default frame, so it waits for the same
  decision as the HQ default.
- **The default path has a slow content cliff.** `mozilla.full` (48.9 MiB)
  takes **153 s** at the default L7, `nci.full` 83 s and `samba.full` 40 s.
  The slowdown follows content: the middle 4 MiB of `mozilla` take 47 s
  and its first 4 MiB 0.94 s. 92% of the profile is
  `sequenceLiteralsPayloadSectionLen` and the Huffman code-length builder,
  reached from the mixed-candidate lookahead's duplicate search. One encode
  of the middle 4 MiB runs 88 duplicate searches on 128 KiB blocks and
  **649,093** single-sequence payload evaluations, about 72 µs each, where
  the first 4 MiB need 568 and no duplicate search. Every duplicate-match
  candidate that passes the length prune is priced with a complete literal
  plan of the block. This is repeated entropy planning on the default path
  of nineteen levels and the next wire-preserving target.

## 2026-12-04 Zstd and Brotli reusable encoders still allocate per warmed call

An allocation audit of the reusable Zstd and Brotli encoders corrects the
earlier assumption that only the Deflate facades lacked retained planning
state. Each encoder encoded the same 1 MiB input four times, then a second
1 MiB input once more; the table counts allocation and resize events of that
warmed call, and a call with every later allocation denied fails with
`OutOfMemory` in every row.

| Encoder call | Level | Events on the warmed call |
| --- | ---: | ---: |
| `LevelFrameEncoder.encodeScratch` | 1 | 52 allocations, 16 resizes |
| `LevelFrameEncoder.encodeScratch` | 3 | 119 allocations, 16 resizes |
| `LevelFrameEncoder.encodeScratch` | 7 | 2,082 allocations, 277 resizes |
| `LevelFrameEncoder.encodeScratch` | 12 | 2,202 allocations, 369 resizes |
| `LevelFrameEncoder.encodeScratch` | 19 | 2,202 allocations, 369 resizes |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q5 | 417 allocations, 190 resizes |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q8 | 1,428 allocations, 358 resizes |
| `PlannedStreamEncoder.encodeChunksScratchWithOptions` | q11 | 24,588 allocations, 1,626 resizes |

Stack traces of the first events locate the sources. Zstd level 1 allocates
in `emitSmallHuffmanLiteralBlock` (a fresh Huffman tree list and payload list
per block), `emitHuffmanLiteralsSectionWithPlan` (four fresh literal streams
of about 48 KiB per block) and `emitFseNormalizedCount`. Zstd level 3 adds
per-block record buffers in `controlled_frame.writeBlockImpl` and the same
literal-section lists through `emitSequenceHuffmanLiteralsSection`. Brotli q5
allocates in `literal_context_split.chooseSuffix` (three buffers of 0.13–0.52
MiB per meta-block), in `considerPlannedMetaBlockPolicy`, and above all in
`lz77.optimalPlanAlloc`, which `writePlannedStreamMetaBlock` calls although
`optimalPlanReuse` with a retained `OptimalScratch` already exists.

The Deflate increment above is therefore the template, not the exception:
retain the per-block buffers in the encoder state, deny every allocation on a
warmed call in a test, and keep the wire byte-identical.

The first slice lands for the Brotli optimal planner. The planned encoder
state now owns an `OptimalScratch` and evaluates meta-block policies through
`optimalPlanReuse`; the retained capacity joins the requested-heap ledger.
On the same 1 MiB input the warmed call drops from **748 to 220** allocation
events at q5, from **2,052 to 1,524** at q8 and from **27,118 to 25,134** at
q11, and the captured wires of all three qualities are byte-identical to the
baseline (2,914,423 bytes, one SHA-256). The remaining Brotli events come
from `literal_context_split.chooseSuffix`, `command_plan.buildAlloc` and the
policy candidate lists.

The Zstd literal section follows. `SmallHuffmanEmitScratch` retains the
Huffman tree, payload, gathered-literal and four-stream lists that the fast
block emitter and the large-sequence emitter previously rebuilt for every
block; `NativeBlockEncodeScratch` owns it, and the retained-bytes helper now
counts arrays of lists so the ledger charges the stream buffers. On the same
1 MiB input the warmed call drops from **76 to 3** allocation events at L1,
from **143 to 55** at L3, from **2,818 to 1,231** at L7 and from **3,093 to
1,506** at L19, again with byte-identical wires (3,883,036 bytes captured).
The controlled match index follows for level 3: `IndexScratch` retains the
prefix head, the sampled prefix nodes, the block links and the per-block
head that `controlled_search.planReuse` previously allocated and cleared for
every block, about 1.3 MiB per 128 KiB block. The warmed level 3 call drops
from 55 to **24** events, 143 before the two Zstd slices, again with identical
wires. On the Brotli side the planned encoder state now owns the
literal-context proposal workspace, so a meta-block whose literal histogram
repeats the retained one reuses the cached proposals: q8 drops from 1,524 to
**1,496** events and q11 from 25,134 to **24,860**.

Two further Brotli slices follow. `SearchBuffers` retains the context
search's two analysis buffers, its tree score cache and its entropy weight
table, so a search that misses the proposal cache no longer builds them; the
warmed call drops to **130** events at q5, 1,392 at q8 and 24,438 at q11. The
optimal parser's command list is retained as well (`buildReuse` into
`state.optimal_commands`): **76** events at q5, **1,338** at q8 and
**24,326** at q11, from 748, 2,052 and 27,118 before the Brotli work. Every
captured wire stayed byte-identical. What remains on the Brotli side is the
long tail of the meta-block candidate evaluation: the adaptive literal split,
the command and distance split search, the distance parameter alternative and
the entropy models each allocate per policy. What remains on the Zstd side
are the HQ path's per-block record buffers, entropy candidates and table
construction. The larger cause came first: for levels above 3 the level
encoder fell back to the one-shot level function, which builds a fresh frame
encoder for the primary frame and for every adaptive split candidate. The
ladder now runs through the encoder's retained primary encoder with the same
candidate set, order and arbitration, and the incumbent frame is kept in a
retained candidate list. The warmed call drops from 1,231 to **1,078** events
at level 7 and from 1,506 to **1,391** at level 19, with wires byte-identical
to the baseline and to the one-shot level encoder on single-block and
multi-block frames. A trace of the first 90 remaining events of the warmed
level 7 call maps them: about 48 in the literal section emitters that
`emitBestSequenceCompressedBlock` reaches with a null scratch, because its
many callers go through the wrapper without a scratch; 12 in
`emitHashMatchCompressedBlockWithSequenceScratch`; 20 in the allocating LZ77
planners that the match planner still calls (`hashGreedyPlanAllocWithPosition`
through `hashGreedyPlanTinyAllocWithAnchor` and
`hashLazyGreedyPlanWithTables`); and the rest in the sequence table plans,
the normalized count emitter and the history preparation. The
audit package is
`docs/performance/reusable-encoder-allocations-20261204/`. The full gate on
`94880aa5`, the HEAD that carried the first slices, passed: **426/426 steps,
6144/6146 tests, 2 skipped, exit 0** (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe`, 13:33–16:11), and the full gate on `a054fdf9`, which
adds the context search buffers and the retained command list, passed with
**426/426 steps, 6145/6147 tests, 2 skipped, exit 0** (16:50–19:27). The
full gate on `6b11758f`, which adds the level encoder's retained adaptive
ladder, passed with **426/426 steps, 6146/6148 tests, 2 skipped, exit 0**
(19:40–23:06 on a cleared build cache). The audit source is also kept at
`/tmp/vort-goal-20261202/decode-refresh-20261203/warm_audit.zig` with its
traces in `warm-audit.txt`.

## 2026-12-04 best-block and wrapped reuse paths landed

The [reusable Deflate encoder](deflate/hash-scratch-reuse-20261204/README.md#best-block-and-wrapped-paths-2026-12-04)
now serves the paths callers actually take. `encodeRawBestWithOptionsScratchReuse`
plans the best-block path of the default lazy level on the retained tables
(`b84a28ef`); the fastest level's one-pass statistics path derives its
frequencies through a comptime token observer while the plan appends into the
caller's token list (`f3637ab6`); and the lazy-head u16 tables, which do not
change the plan, no longer force those inputs back to the allocating planner
(`9b717b4b`). The best-block dispatch writes into a caller-provided writer, so
`RawDeflateEncoder`, `ZlibEncoder` and `GzipEncoder` expose best, level and
fixed reuse methods in allocating and append form (`5b50d887`, `a4359916`).
A warmed level encode of the fastest or the default level appends with no
allocation behind a caller prefix, and a failed cold call keeps the prefix.

The wire equals the one-shot encoders for levels 0, 1, 2, 6 and 9 across the
scan, tiny, lazy-head, stored and refined regimes. A quick in-process
ReleaseFast screen (median of three runs on a development host) puts the
reusable best path **27–55% faster** for level 1 and **33–40% faster** for
level 6 at 48 KiB, 64 KiB and 1 MiB. The one-shot facades and the
allocating-preset rows are unchanged.

`1658f05c` closes the acceptance rule scoped below: `reusableHash` adopts the
retained table and token capacity into the requested-heap ledger once per
call, so a budgeted call also reuses the scratch, the profile peak equals
the counting allocator peak, and a cap below the warmed capacity is refused
before any retained byte changes. The full gate on `fea83fd8`, the HEAD that
carried this entry, passed: **426/426 steps, 6135/6137 tests, 2 skipped,
exit 0** (`zig build -j12 test check check-wasm -Doptimize=ReleaseSafe`,
06:51–09:52). It supersedes the gates started on `5e89333a` and `a4359916`,
which were stopped before completion and whose commits it contains.

The split encoders follow (`8d152015`, `5bc5241b`). Each split block plans a
window of history ahead of the chunk, and the adaptive search scores several
candidate splits per horizon; both now plan through the retained tables, the
fixed-size wire through a scratch-aware block writer and the adaptive wire
through a `SplitPlanner` threaded through its choosers and scorers. The wire
equals the one-shot split encoders for levels 1, 2, 6 and 9 with and without
a preset dictionary, a warmed search runs with allocations denied, and the
same screen puts the reusable split paths **about 3.2x faster** for level 1
and **about 2x faster** for level 6 on 1 MiB. The best-block wire with a
preset dictionary follows the same pattern (`66a3a84d`): the hash and lazy
dictionary planners plan through a retained `DictionaryGreedyScratch`, and the
ledger contracts cover the dictionary wire. The full gate on `d46125cd`, the
HEAD that carries these three commits (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe`, 09:57–12:50), passed: **426/426 steps, 6141/6143
tests, 2 skipped, exit 0**; its log is `full-gate-d46125cd.log.gz`.

## 2026-12-04 full-hash scratch landed for the fast and default parsers

The [scratch-reuse increment](deflate/hash-scratch-reuse-20261204/README.md)
closes the gap scoped below for the two parsers the fast and default Deflate
levels use. `HashGreedyScratch` and `LazyHashGreedyScratch` retain the 32 Ki
head table and the predecessor table across calls, `planTokensScratchReuse`
routes the default-strategy hash and lazy parsers through them, and
`RawDeflateEncoder.encodeFixedWithOptionsReuseAlloc` allocates only the output,
and the append form (`5e89333a`) writes into a caller-owned output list so a
warmed caller allocates nothing end to end. Tokens and stats equal the
allocating planners, a warmed scratch plans and writes a second input with
every later allocation and growth denied, and the fixed wire equals the
one-shot encoder across every planner regime. A quick in-process
ReleaseFast screen puts the reusable path **17–18% faster** than the one-shot
path at 64 KiB and 1 MiB for both parsers. The one-shot facades and the
allocating-preset rows are unchanged; a requested total working memory still
takes the budgeted one-shot path because its ledger does not yet describe
retained scratch. The full gate on `5e89333a` was superseded by the gate on
`fea83fd8` (`zig build -j12 test check check-wasm -Doptimize=ReleaseSafe`,
06:51–09:52), which passed: **426/426 steps, 6135/6137 tests, 2 skipped,
exit 0**. Its log carries the two known `failed command` noise lines; the
Build Summary is authoritative.

## 2026-12-04 full-hash scratch gap scoped

The 2026-11-26 note that ordinary Deflate reusable facades lack a prepared
matcher still holds and is now scoped to one path. `RawDeflateEncoder`
(`src/deflate/encode/raw_encoder.zig`) keeps only an allocator and an unused
`scratch` list; every `encode*Alloc` call delegates to a one-shot function.
`planTokensAlloc` dispatches to the scan plan, the tiny hash plan or the full
hash plan, and LZ77 already retains scratch for the tiny, dictionary and
optimal parsers (`TinyGreedyScratch`, `DictionaryGreedyScratch`,
`OptimalScratch`, `PreparedOptimal`). The full hash plan, the default for
inputs above the tiny limit, has none: `hashGreedyPlanAllocWithPosition`
allocates `head` (32 Ki entries, 128 KiB as i32, memset to -1) and `prev`
(up to 128 KiB) on every call and frees them before the tokens are written.

The template exists. `hashGreedyPlanAutoTinyScratchReuse` appends into a
caller-owned `ArrayList(Token)` and calls `hashGreedyPlanWithTablesReuse`,
which is generic over the table type and can take the full i32 tables
directly. It hard-codes the non-ring predecessor layout, so the slice is:

1. add a `comptime ring: bool` parameter to `hashGreedyPlanWithTablesReuse`
   and pass `false` from the tiny caller, which keeps that specialization
   byte-identical;
2. add `HashGreedyScratch` retaining `head` and `prev`, with
   `retainedCapacity` and `deinit`, and
   `hashGreedyPlanAutoScratchReuse(tokens, scratch, allocator, input, options)`
   that mirrors `hashGreedyPlanAllocWithPosition` including the
   `never_inline` ring specialization and the i32/isize fallback;
3. give `RawDeflateEncoder` the scratch and a token list, and add
   `encodeFixedWithOptionsInto`-style methods that write into a caller's
   output slice.

Acceptance is the 2026-11-26 rule: after prepare, different inputs within
the declared capacity must encode with alloc, resize and remap denied, the
wire must stay byte-identical to the allocating path, and the requested-heap
ledger must charge the retained capacity once rather than per call. Keep the
scan/tiny/full dispatch and the table geometry unchanged. This is a
functionality increment first; measure its throughput effect on the 64 KiB
allocating rows only after the contracts pass.

## 2026-11-26 compact modeled DP and adjacent lanes: rejected pilot

The [complete pilot package](br/modeled-lanes-20261126/README.md) uses unchanged
main `f60685e5` public Brotli code as baseline and a frozen combined candidate:
compact u32 single-model costs/steps, adjacent paired DP lanes, one paired
length-choice loop, and a per-position prefix load. Both retain the original
q8/generic/window16 policy, candidate order, budgets and complete initial wires.

Two AB/BA rounds over twelve original 64 KiB inputs retain 24 pairs/48 timed
operations. Throughput geometric mean is **1.009892x**, NCI **1.051026x**, and
Mozilla **0.909809x**. The unchanged 1.03x/1.20x/0.98x point gates fail; this
combined candidate is **rejected and unmerged**. No sample is removed or
repeated, and no vector/layout/component cause is inferred from this epoch.
Native ReleaseSafe and actual WASI each pass 12 runner tests, including real
scalar token/stats comparison, high unsigned-cost dictionary selection and
single-model allocation-failure sweeps. All initial wires are byte-equal and
decode with pinned Brotli 1.2.0. Full six-round CI, controls and requested-heap
acceptance are not run after the failed screen.

A fresh existing-ELF public q8 profile retains 3502 samples. Leaf symbol cycles
are outer inlined-model planning **39.75%**, initial optimal parsing **19.83%**,
and external `matchLength` **4.38%**, including provenance/SHA/IO/kernel work.
Positive readelf line coverage is **47.5349%**; compiler line zero remains
unattributed. This directs structural work without treating sample percentages
as clean encoder stage time. A functionality audit also confirms ordinary
Deflate reusable facades still lack a prepared matcher/workspace capability;
close that gap with explicit ownership, warm allocation checks and unchanged
wire/error/resource contracts before further isolated codec tuning.

The next prepared fixed owner must retain typed matcher/token capacities and
a stable shared Lease. Current arena-operation cap/profile scopes allocate a
fresh control state, so retained arena backing alone does not meet zero-heap
warm acceptance. Preserve the existing scan/tiny/full hash dispatch and table
geometry; do not replace the full matcher with tiny tables. Validate different
inputs inside the declared capacity with alloc/resize/remap denied after
prepare, including profile, exact cap and inherited sticky-budget cases.

## 2026-11-26 controlled Zstd index: full L3 gain, rejected by level controls

The [complete controlled-index screen](zstd/controlled-index-20261126/README.md)
compares frozen `2d798695` public L3 with exact contiguous three-byte hashes,
block-local matching with history, compact prefix positions and reduced index
initialization. The scalar Source oracle, global sampling stride, extra-edge
seed order and duplicates, search budget 24 and complete output remain fixed.
Earlier hash/local and incumbent-bound variants remain separate pilot epochs;
their differences do not identify individual component contributions.

Six AB/BA rounds retain all twelve original full Silesia inputs: 72 pairs and
144 timed Vort operations. Candidate/baseline throughput is **1.177268x**, with
paired round-block 95% CI **1.167228–1.188514x**. NCI reaches **1.275295x** and
the weakest primary row, x-ray, **1.084735x**. All primary gates pass. Fifteen
64 KiB public L3/level1/2/8/19 controls retain 90 pairs; **NCI L8 is 0.975321x**
and **Mozilla L2 is 0.979686x**, below the unchanged **0.98x** floor. The complete
candidate is **rejected and unmerged**. No samples are removed or repeated.

NCI L8's paired CI is **0.936610–0.999424x**; Mozilla L2's is
**0.945163–1.002156x**. The latter includes parity and does not establish a
causal source regression. Both point estimates still fail the declared floor;
the slow samples remain evidence, rather than grounds to waive the controls.
The independent reducer validates input/ELF/reference identity, raw samples,
chronology, settings, length mixes and initial complete wires. Its exit 1 is
the expected acceptance failure with evidence integrity passing.

Native Zstd passes 1491 tests, encoder controls 62, scalar/planner native and
actual WASI 23 each, and untouched-baseline large-prefix record equivalence one.
The public requested-heap adapter passes 170 resource operations and two
allocator self-tests. Seven multi-block inputs save **524288 bytes** of peak;
full NCI peak remains **10762377 bytes**, while cumulative allocation falls
**492794119 → 359100679 bytes**. Request counts are unchanged. Backing OOM
injection covers ordinals 0/1, not all ordinals or actual host exhaustion.
These requested-heap figures are separate from RSS and throughput acceptance.

Secondary full-input default-preset observations give main/candidate throughput
**0.077467x/0.090284x** libzstd 1.6.0 at **1.066077x** reference size. Window
policies differ; this reserved development-host window is neither a matched
quality frontier nor industry leadership. Only the main column is merged.
Next isolate the failing level paths and remove whole-operation waste without
changing quality, budget, original inputs or the control gates.

## 2026-11-26 public Zstd L3 evidence correction and actual search profile

The allocating Zstd benchmark now captures the effective public primary from
`nativeEncodeLevelDiagnostics`, matching `Pair.encodeVort`. Default L3 reports
controlled greedy, search budget 24 and rep-beam disabled; previous raw samples
reported the nominal resolver's auto/64/true. Explicit native options retain
their exact settings, and `fast_parser` is now recorded for level 1/2 policy.
This changes evidence metadata, not compression policy or throughput.

The [actual public L3 profile](zstd/public-l3-profile-20261126/README.md) uses the
original full NCI bytes and libzstd 1.6.0 with the default level entry point.
Its function-symbol leaf cycles are controlled `matchAt` **21.84%**, `planReuse`
**20.43%**, `findBest` **17.09%**, and `Index.seed` **13.26%**. Their non-overlapping
sum is **72.62%** of all sampled cycles, including reference, checksum and
validation work. `planReuse` self cost includes inlined helpers; inclusive
percentages overlap and the root call chain is partially unresolved. These
are diagnostic observations, not a clean-host throughput or pure-stage matrix.

Prioritize the current controlled-search/index lifecycle before assuming
winner-only fallback planning is the dominant L3 cost. The current L3 path
does not run the historical legacy five-parser sweep or per-call candidate
threads. Historical Zstd source is unchanged, but the original nonquiet
throughput epoch and incorrect nominal metadata stay historical and unmodified.

## 2026-11-26 adjacent extents and frontier caps: pilot screens not accepted

Both isolated follow-ups retain the accepted V7 output bytes and original
public q8/generic/window16 settings. Each two-round screen covers all twelve
fixed 64 KiB inputs, with one AB and one BA pair per row: 24 pairs/48 timed
calls. The [4 KiB exact adjacent-match cache](br/match-extents-20261126/README.md)
gives throughput **0.992589x**, NCI **0.983570x**. The
[known-frontier comparison cap](br/frontier-caps-20261126/README.md) gives
**0.998768x**, NCI **0.986424x**. Both also close the lazy proposal cache before
optimal scratch; these combined variants do not isolate any single cause.

All initial complete wires pass full-byte comparison and pinned Brotli 1.2.0
decode. Extent fixtures and actual scalar parser comparisons pass; frontier
fixtures prove that a result equal to the comparison cap still examines later
cheaper distances. Correctness did not produce the required ROI. The routes
remain unmerged, all raw samples/negative rows remain, and the pilot does not
claim a confidence interval or completion of the full acceptance matrix.

## 2026-11-26 paired search and exact histogram proposals: accepted increment

The [complete V7 gate](br/histogram-proposals-20261126/README.md) combines the
frozen compact paired-model search with one operation-owned complete-histogram
proposal workspace. Every call still collects and validates its own Analysis;
exact full fields permit complete proposal reuse across changed commands.
Successful misses transfer the actual allocated counts, and scope cleanup
uses the original codec allocator. Reference/mode/prefix choosers remain
independent. Actual public profile prefixes observe all 29 reused slots across
103 context calls, each with zero scorer work.

The reserved development-host A/B retains 90 pairs/180 timed calls and all
complete current wires. Candidate/baseline elapsed is **0.847995x**, round-block
95% CI **0.846121–0.849327x**, or throughput **1.179252x**. NCI is
**1.217277x** over twelve pairs (**1.214241x** primary-six); the weakest primary
row is x-ray **1.078964x**. The unchanged 1.03x/1.20x/0.98x gates pass.
Separate public q4/q11/legacy-ratio controls pass **1.010035x/1.030885x/1.012216x**
on the declared Mozilla 64 KiB input, retaining 18 pairs and 1224 timed calls.
Independent raw/CI recomputation confirms all gates without removing samples.

Fourteen inputs pass all 42 requested-heap cap operations plus six
backing/ownership/handoff tests. Silesia peak/allocated/acquisition attempts
are **0.794524x/0.839044x/0.932828x** baseline. **Opaque peak grows 4.33%**;
the accepted scope retains this negative control, below the architecture's
5% bound. These force-moving requested-heap figures are not RSS or isolated
cache contributions. Final native Brotli passes 1721 tests with one platform
skip; x86/actual WASI real-chooser gates and narrow Deflate/Zstd controls pass.

The 72-pair null-workspace plumbing control gives elapsed **1.004252x** relative
to frozen paired-only, CI **0.998935–1.009597x**. It neither isolates pointer
layout nor proves a layout regression. Earlier v4/v5/v6 remain rejected as
standalone candidates; their different timing epochs do not identify V7's
component contributions. This accepted internal increment does not establish
historical-regression repair, reference parity or industry leadership. Continue
removing repeated search/emission and unnecessary retained phase lifetimes.

## 2026-11-26 complete context histograms: larger sharing boundary observed

The [isolated untimed diagnostic](br/context-histograms-20261126/README.md)
captures all 103 context analyses across the twelve original 64 KiB rows.
Twenty-nine full histograms repeat; all complete proposal fields also match.
Twelve repeats have different full-command field digests, one in every row.
The other seventeen have the same digest, which does not prove exact command
equality. No snapshot or context event is truncated. These observations show
why one immutable command-slice owner misses real sharing opportunities; the
earlier zero full-model/command-result hits did not establish zero histograms.

The repeated records execute 20,379 tree scorer calls. All original analysis,
scoring and allocation/cleanup still execute. Sixteen preallocated diagnostic
slots request 4,218,496 bytes outside codec heap. Direct observer time is
outside the original context stage timers, but outer wall times and cache
effects remain instrumented. This is neither a throughput sample nor a
measured codec heap/RSS improvement. Twelve focused runner tests and all
twelve public wire/round-trip checks pass; initial wire hashes match c2.

Preserve the complete canonical bytes, command digests, fixed chooser policy,
source closure, events, proposals and independent reduction. Prototype a
charged owner that shares complete proposals after actual collection and
threshold handling with full histogram equality. Keep current wire bytes and
the original whole-operation, NCI and public-control gates. There is no accepted
optimization or preset change in this evidence publication; v4/v5/v6 remain
rejected. The controlled historical q8 regression below remains unresolved.

## 2026-11-26 parameter-family context reuse gate: not accepted

The isolated v6 parameter-family owner shares complete literal/context
proposals only for one immutable input and commands slice. Changed slices
retain independent analysis. Fixture, real analysis and full Brotli checks
pass (full ReleaseSafe 1715 passed, one skipped); all twelve primary initial
wires and three public controls remain byte-identical to c2.

Actual public q8 diagnostics show Mozilla proposal builds **10 to 9**. The
observed same-commands parameter branch slots perform **2 to 1** analyses;
NCI remains **8 to 8**. Mozilla details cover only the first eight builds in
each run, while the complete event sequence remains available. Do not compare
their different detail prefixes as full-row totals or invent a cache-hit ID.
Fourteen-case resource checks pass 42 caps and six budget-layer tests. Whole
requested-heap peaks are unchanged; twelve-row allocated bytes are
**0.995316x** baseline under the existing forced-moving policy.

The completed reserved-host primary A/B retains 90 pairs/180 timed calls.
Candidate/baseline elapsed is **0.982508x**, paired round-block 95% CI
**0.975227–0.990389x**, or throughput **1.017804x**. It misses the unchanged
1.03x aggregate target. NCI is **0.986537x**, below its 1.20x repair target;
ooffice **0.974209x** and samba **0.969958x** miss the 0.98x control floor.
Separate q4/q11/legacy-ratio controls pass at **1.002646x/1.046321x/0.998576x**,
but do not override the primary failures. All observations and outliers stay
in the evidence. **The candidate remains rejected and unmerged.**

The result does not prove the new borrowed pointer or option layout caused
the losses. A follow-up must isolate the parameter-family boundary while
retaining actual analysis reuse and measure any layout-only control before
attributing the regression. Smaller scoped work still needs the declared
whole-operation and control gates; correctness alone does not justify adoption.

## 2026-11-26 compact single-DP gate: not accepted

The isolated v5 candidate compacts the first modeled parser as well as the
paired feedback solve. Native, x86 and actual WASI focused checks pass 22/22
each; full Brotli ReleaseSafe passes 1710 tests with one skip. All twelve
primary initial wires and three public-control initial wires remain identical
to the c2 baseline. Separate resource checks pass fourteen inputs with three
caps each, plus six budget-layer backing/ownership tests.

Its completed reserved-window primary A/B retains 90 pairs/180 timed calls.
Candidate/baseline time is **0.936338x**, paired round-block 95% CI
**0.931581–0.941412x**, or **6.80%** whole-matrix throughput improvement.
NCI throughput is **1.164719x**, below the unchanged **1.20x** target.
The separate public controls retain eighteen balanced process pairs and
1224 timed calls: q4 reaches **1.000125x**, q11 with the explicit 8 KiB
command-state cap **1.031473x**, and legacy ratio **0.976641x**.
Ratio therefore misses the unchanged **0.98x** floor. Its broad interval
does not justify removing observations or calling the control passed.

The candidate **fails the merge gate** and stays unmerged. Compared with the
original baseline, twelve-row requested-heap peak is **0.737182x**, cumulative
allocated bytes **0.806787x**, and acquisition requests **0.909190x**.
Compared with v4, those resource ratios are **0.973771x**, **0.947674x** and
**0.969000x**. Forced-moving requested heap is not native RSS; unchanged
Dickens/opaque peaks show why static DP savings cannot predict whole-operation
peak. The v4/v5 timing epochs are separate and do not establish their causal
source delta. Preserve both rejected experiments before choosing the next
measured context/entropy-planning boundary.

## 2026-11-26 original allocating-preset matrix complete

The original fixed-source `4a9796b0` collector completed **216/216** conditions,
set its manifest complete flag and exited zero on its original session. An
independent full verifier also exited zero and checked all raw samples.
The eighteen codec/size/preset groups each contain twelve corpus rows, with
1224 primary-reference measured pairs and 432 Deflate warmup rounds retained.

Full-file Vort/reference throughput is **0.368214x/0.147514x** for Deflate
L6/L9 (L9 reference libdeflate L12), **0.077671x/0.378423x** for public Zstd
L3/L19, and **0.064354x/0.918724x** for Brotli q8/q11. Compressed sizes remain
separate tradeoffs in the complete archive. These numbers are observations
from the original development-host epoch with recorded concurrent validation;
they are not quiet-host acceptance or current-main performance claims.
In particular, `4a9796b0` predates the subsequently merged complex fixed
block-length Huffman repair. Keep the old checkpoints and their CI identities
alongside the full results, without replacing them or restarting the collector.

## 2026-11-26 reserved-window paired-search result: not accepted

The [completed reserved-window run](br/modeled-search-20261125/README.md)
retains all 90 balanced pairs and 180 timed calls on the same frozen v4
candidate. The original full-file q11 child finished naturally; its parent
collector stayed stopped throughout the measurement window and resumed
automatically afterwards. The original fixed-source matrix reached 193/216
completed conditions after resumption.

Candidate/baseline time is **0.925487x**, with paired round-block 95% CI
**0.922318–0.928477x**: whole-matrix throughput improves **8.05%**. Every
initial complete wire remains identical, and the weakest control reaches
**1.013705x** throughput, above the 0.98x floor. However, NCI reaches only
**1.181598x** throughput, below the predeclared **1.20x** repair target.
The candidate therefore **fails the merge gate**. Overall improvement and
resource savings do not lower or replace that weak-row threshold.

This was a temporarily reserved development-host window, not an industry
ranking. Its original copied analysis metadata still calls the statistics
nonquiet; the separate reservation and process interval records establish
the actual run boundary without silently rewriting the raw report.

Keep v4 unmerged and preserve its complete positive and negative evidence.
The next isolated candidate compacts the first modeled parser's costs/steps
and avoids its final token duplication while retaining the existing wider
bounded branch for unsupported inputs or prices. Static DP storage can be
8 bytes per position; actual full-encoder speed, peak, quota refusal and
allocation cleanup still require fresh validation and a fixed-source A/B.

## 2026-11-25 bounded paired modeled-search screening

The [four-stage evidence package](br/modeled-search-20261125/README.md)
preserves the paired-search prototype, exact both-model cost pruning,
first-modeled-pass pruning and compact four-anchor index as separate frozen
experiments. Each stage retains 90 AB/BA pairs and 180 timed calls across the
same twelve 64 KiB inputs. These compare current-policy baseline `c2c8f250`
against the candidate; the inherited `old_exact` slot is not the historical
`0a673757` source used by the regression audit.

The final screen gives candidate/baseline elapsed **0.924485x**, a descriptive
paired round-block 95% CI of **0.922207–0.926429x**, and throughput **1.08168x**.
All initial complete wires match the baseline byte for byte; timed outputs
are checked by length/mix rather than complete hashes. The pair-only stage
gains only 2.92%, below the default 3% gate. Final NCI throughput is **1.19040x**,
still below the declared 20% weak-row repair target. These nonquiet
development-host screens do not establish acceptance or competitor parity.

Separate untimed requested-heap measurements cover fourteen cases with
unlimited, exact-peak and peak-minus-one caps. Final/baseline geometric peak
is **0.757038x**. Exact caps preserve the same wires, peak-minus-one returns
`WorkingMemoryLimitExceeded`, and caller-freed outputs leave zero live
requests. This uses forced-moving growth in the existing tracking allocator;
it is not a native RSS, stack or in-place-remap measurement.

The reviewed source passes the native, 32-bit x86 and WASI focused gates
(14 tests each) and the full Brotli ReleaseSafe suite (1710 passed, one
platform-specific skip). The optimization remains unmerged while the existing
driver waits for the original full-file q11 sample to finish naturally, then
runs the frozen candidate in a reserved measurement window and resumes the
original 216-condition collector. Preserve the source, corpus and predeclared
gates when making the acceptance decision.

## 2026-11-25 q8 feedback cost and repeated search work

The [single-flag control](br/q8-feedback-control-20261125/README.md) changes
only q8 entropy feedback in an isolated source overlay. Across the fixed
twelve 64 KiB rows, feedback-on requires **2.08130x** time (descriptive paired
CI **2.07622–2.08690x**) for size **0.984679x**. Mozilla, ooffice, sao and x-ray
return identical complete wires in both controls. This does not authorize
dropping the other eight rows' real compression gains from the default.

The same bundle rejects the initial exact-result cache idea: all twelve rows
have distinct modeled prices and distinct command sequences. It also records
four-pass search profiles with current wire identity. Every row's three
modeled passes repeat the same chain/match/choice work counts; NCI makes
9,754,161 match-length calls across those passes. Its modeled index cost is
only 1.10%, so merely retaining the index is insufficient. The next candidate
shares one bounded match scan between two independently priced DPs and avoids
materializing the worst-case 16 MiB frontier. It remains an unmerged experiment
until complete wire, resource and whole-operation performance gates pass.

## 2026-11-25 controlled q8 source regression

The [same-probe source A/B](br/q8-source-regression-20261125/README.md)
compares exact historical source `0a673757` with `c2c8f250`. Both use public
allocating q8/generic/window16, Zig 0.16.0 ReleaseFast, identical target
features and CPU2, with encode and free inside one uninterrupted timer.
Across twelve 64 KiB Silesia inputs the current/old paired time ratio is
**3.8338x** (fixed-row round-block 95% CI **3.8176–3.8523x**), for encoded
size **0.956581x**. All twelve rows are slower. The 90 pairs include six
primary rounds per row and six extra rounds on three weak rows; the aggregate
uses only the primary rounds. Pinned cross-library decoding passes every
initial complete wire, and the old source reproduces the three historical
weak-row goldens with explicit window16.

This confirms a substantial q8 latency regression on the declared source A/B,
not merely a change in benchmark reporting. The development-host run overlaps
the original CPU15 collector, so it remains observational and does not rank
competitors or isolate one commit's contribution. Default q8/q9 feedback
expansion is an identified mechanism, but intermediate-source controls are
still needed to attribute its exact share. Prioritize recovering throughput
with shared search/context work; further default effort expansion must pass
speed/size gates together.

## 2026-11-25 historical preset latency audit

The [history audit](performance-history-audit-20261125/README.md) freezes
and uniformly reduces the twelve matching 64 KiB inputs. Brotli q8's recorded
allocating latency grew 3.66687x while encoded size fell to 0.956581x of its
old value. Input hashes, requested Brotli 1.2.0 library bytes and reference
wire hashes agree. The old source is exactly `0a673757`; the newer allocating
epoch is `4a9796b0`. Window requests, warmup and CPU differ, so these are
cross-epoch observations rather than a controlled source A/B. Deflate L9's
same-input/same-wire 64 KiB history gives 0.925715x time and does not show an
aggregate slowdown; it is not credited as a causal source speedup.

Commit `cf4e870c` explicitly enabled q8/q9 entropy feedback and recorded
increased text-row latency. A default quality policy that does more work for
smaller output must be described as a speed/size tradeoff, not a speed win.
Investigate that workload expansion together with repeated parse/context
preparation. The audit binds the historical source for a new controlled
comparison against `c2c8f250` using one allocating probe and explicit window16;
it does not attribute the whole observed increase to one commit.

## 2026-11-25 complete 1 MiB allocating-preset cohort

The [same current epoch](modern-encode-refresh-20261125/README.md) now retains
all 72 conditions at 1 MiB as well as the original 64 KiB cohort. Across twelve
corpora, Deflate L6/L9 reaches 0.38189/0.15748x reference throughput at
1.0130/1.0045x size (L9 reference is libdeflate L12). Public Zstd L3/L19 is
0.08173/0.47871x throughput and 1.0259/1.1840x size; Brotli q8/q11 is
0.06099/0.30491x throughput and 0.9881/1.0472x size. The actual full-file
cohort continues in the original process. Those pending rows remain outside
this checkpoint; no codec speedup is attributed to the measurement repair.

## 2026-11-25 current allocating-preset checkpoint

The [current 64 KiB checkpoint](modern-encode-refresh-20261125/README.md)
binds source `4a9796b0` to all twelve Silesia files, six declared policies and
408 measured primary pairs. Its complete 72-row cohort gives throughput
ratios to pinned references of 0.39837/0.52638 for raw Deflate L6/L9,
0.09814/0.66500 for public Zstd L3/L19, and 0.01363/0.27483 for Brotli q8/q11.
The Deflate HQ reference is L12. Brotli uses generic/window16, with an explicit
8 KiB command-state cap only on q11. Size tradeoffs and intervals remain
separate in the linked report. The declared 216-row run continues through
1 MiB and actual full files; this checkpoint does not establish those results.

The [measurement contract repair](encoder-evidence-contracts-20261125.md)
eliminates Deflate's independent fastest-round selection and reference
compressor reuse outside the timer. It also aligns Brotli's HQ preflight and
timing options, declares the effective window/HQ mode, and warms both sides
before a numeric-quality round. These are measurement fixes, not codec wins.

## 2026-11-25 explicit-window q8 diagnosis

The [six-run q8 diagnostic](br/q8-explicit16-profile-20261125/README.md)
uses the actual generic/window16 policy and preserves both frozen NCI/Mozilla
wire hashes. It records 16/33 successful physical outputs per run, of which
15/32 are ultimately lost. Wire events are complete in all runs; Mozilla's
auxiliary context details retain only the first eight of ten calls. The
wire-only evidence gate validates that exact prefix and labels its coverage
incomplete. Thirty Python regression tests and two Zig binding tests cover
the measurement contract; the bundle can be verified offline.

The traced cost distribution changes the next priority: NCI spends 74.25% in
four optimal parses, while Mozilla spends 56.07% in context proposals. Fixed
literal/command/distance split wire and evaluation events are all zero in
these two rows. Mozilla instead has 24 adaptive-distance evaluations and ten
physical outputs, all eventually lost. Shared split-planning time has no
per-family subdivision, so zero candidate events do not prove zero planner
cost. These instrumented shares route investigation; they do not predict a
normal-encoder speedup or establish competitor parity.

## Next measured structural boundary

The [fixed block-length repair](br/fixed-length-complex-20261125/README.md)
closes a functional blocker found while preparing this boundary: legal five-
and six-symbol fixed length trees previously failed at `simpleCode`. Shared
RFC geometry and prepared complex length codes now preserve simple wire bits
and pass focused native/32-bit/WASI and complete-stream libbrotli checks. The
full native Brotli suite passed 1707 tests with one platform-specific skip.
No throughput gain is attributed to this functional repair.

Current q8 can execute a lazy seed plus four optimal proposals, followed by
context and split candidate families. Static dictionary proposals are already
precomputed, and command-model lifetime reuse is already present. Do not
repeat those completed changes or apply old two-pass/wire-count descriptions
to the current source.

The fixed command/distance split family remains a bounded reuse design from
the source audit: several literal/context variants still reconstruct entropy
plans and physical wires. `encodeEntropySplitCandidateAllocRecorded` enumerates the
variants; `encodeEntropySplitWireCandidateInternalAllocRecorded` then reaches
the complete command writer. A shared symbol/entropy plan with exact counting
could retain the existing candidate order and strict-smaller rule while
emitting only that family's winner. `prepared_command_distance.supported`
currently excludes split shapes, so its common plan cannot simply be reused.

Prioritize per-pass search profiles for NCI's four optimal parses and complete
context-preparation/scoring details for Mozilla's ten context calls. Establish
which model-independent index/frontier work can be reused without changing
any parser decisions, then test that structural change with ordinary public
encoding and exact wire gates. Keep the fixed-split family as a later target
until a declared corpus row actually exercises it. Physical wire counts must
exclude pure evaluations and include replaced intermediate winners; truncated
event logs cannot establish exact counts. No encoder performance prototype is
adopted from these diagnostics alone.

## 2026-12-17 controlled-index IPC construction

`48768f4` removes unused prefix initialization, dense predecessor resets,
virtual block-byte hashing and modulo-based construction iteration. The current
Boltha `cfb826c` complete-stream integration measures 1.27959480x paired geometric
mean (95% CI 1.23898113–1.32153977), with unchanged 24,024-byte Zstd output.
The earlier initialization-only screen is rejected at 1.14819063x.

Twelve 4 KiB public level 1/2/8/19 rows pass their predeclared paired-geomean
0.98x floor. Text/L1 is weak: geometric mean 0.98283759x, median-time ratio
0.97713122x and CI 0.95877487–1.00750422; do not claim all-level statistical
non-regression. Cold no-prefix IndexScratch retained capacity saves 196,736
requested bytes; full encoder RSS is outside that probe. Actual ELF .text
shrinks 400 bytes. [The evidence package](zstd/controlled-index-ipc-20261217/README.md)
records source epochs, weak controls and the completed original gate: 573/573 steps succeeded; 6535/6537 tests passed (2 skipped), exit 0.

## 2026-12-17 linear short-match IPC frontend

`4f7bab7` moves linear `findBest` probes through an exact inline first-eight-byte
mismatch frontend and extracts the matcher into a cohesive module. Optimal
probes retain the original outlined guard/scanner boundary, with the block
scanner explicitly inline. Full match length/distance, Record and Profile
comparisons, probe budgets, and compressed wires retain their prior behavior.
This refinement passes all 12 public Zstd level control rows; the original
complete IPC screen measures 1.15801220x paired geometric mean (95% CI
1.13856659–1.17778993), with LZ4 at 1.00434442x.

Fresh matched builds on Boltha `453f256` give Zstd 1.16532016x (95% CI
1.15539382–1.17533178) and LZ4 0.99198026x (CI 0.96989963–1.01456357,
worst pair 0.96206225x). This epoch retains all 20 samples separately from
the original 140 samples. Actual executable `.text` grows 1,920 bytes;
no full encoder RSS improvement is claimed. Zstd/LZ4 stream wires remain
24,024/72,712 bytes and byte-identical to their matched baselines.

The accepted source completes the new full Vort gate: 573/573 steps succeeded,
6,544 tests passed and two skipped, session 33837, exit 0. Rebase onto the
documentation-only `ab55f7f` preserves all three timed/gated source blobs;
the integrated Boltha full gate then completes 215/215 steps and all 17,964
tests, session 57482, exit 0. [The permanent evidence](zstd/linear-match-front-ipc-20261217/README.md)
preserves both terminal records, source identities, complete raw samples,
the rejected V1 boundary, and the preliminary V2 generated-code failure.
Three additional reference pairs measure 0.17484173x arrow-rs 59.1.0/libzstd 1.5.7 IPC
write throughput; they are an independent observation, and the remaining
end-to-end performance gap is the next optimization target.

A new complete IPC profile of frozen Boltha `453f256` / Vort V2 records 4,511
cycles samples, zero lost records and zero parse failures. Function-level own
sampled period is 41.95265% in `findBest`, 13.56953% in `planReuseWithIndex`,
5.40294% in `Index.seed` and 0.77644% in `extendBlock`. The capture includes
setup, one wire verification, 256 warmups and 2,048 writes; its elapsed output
is diagnostic rather than an acceptance measurement. All 73 unresolved top
frames remain in the denominator. The old `48768f4` profile retains its earlier
source scope and is not combined with this capture.

Routing current-block candidates through direct matching when Source has a
dictionary/history prefix has a precise correctness boundary: convert the
absolute candidate to its block index and preserve the true distance. It did
not appear as a leading sampled hotspot in this workload. The next candidate
prepares fixed-position geometry and the query's first eight bytes once for
validated probes, restricted to prefixless sources with at least eight bytes
remaining. It retains candidate reads, exact match extension, prices and probe
order. Complete Record/Profile differentials, generated-code inspection and
paired full IPC controls must establish its correctness and measured value.
The indexed-ties experiment retains its REJECT decision; the new attribution
of inline matcher work to `findBest` alone does not reopen that result.

The separate demand-index attempt retains eager construction for small blocks,
optimal parsing, profiling and aliased input/output/workspace borrows. It
passes full Record/Profile comparisons and byte-identical complete IPC
readback, but its one 20-sample primary screen measures 1.02144582x (95% CI
1.00108239–1.04222347), below the predeclared 1.03 floor. The candidate is
REJECT and its worktree is restored; no level controls, repeated timing or
production merge followed. Generated `.text` grows 1,744 bytes, with the
original 2,296-byte `findBest` symbol unchanged. The rejected source and
all samples are retained in the Boltha demand-index evidence package.

## 2026-12-17 validated linear query preparation

`9130527` prepares geometry and the query's first word for validated prefixless
linear probes with at least eight bytes remaining and Profile disabled. The
shared inline search body specializes this path at the existing search boundary;
Profile-enabled, prefix and tail calls retain their read/write order. A legal
Profile/block alias exposed an initial 8-versus-7 match-length defect before
timing; the corrected restriction and regression retain the original behavior.

The one current Boltha `453f256` complete-stream screen measures Zstd
1.09103268x (95% CI 1.08108594–1.10107093), LZ4 1.01399829x, and unchanged
24,024/72,712-byte wires. All 12 control row geomeans exceed 0.98; repeat/L2
is weakest at 0.99829511x. Slow pairs and lower CI values remain evidence:
repeat/L1 has worst pair 0.95718711x and CI lower 0.95313587x, and text/L2
has worst pair 0.96833209x and CI lower 0.96457366x. All 140 samples remain.

The final source passes the new complete gate, session 44553, terminal b18ceb,
exit 0: 573/573 steps succeeded and 6,547 tests passed with two skips. After
successful dependency integration, Boltha session 89884 returns actual
terminal 618f84, exit 0: 215/215 steps and all 17,964 tests pass. Source hashes
match the timed final implementation after the documentation-only rebase.
The [complete evidence](zstd/prepared-query-ipc-20261217/README.md) preserves
initial alias failure, the correct but untimed preliminary structure, final
Record/Profile and independent readback receipts, and both terminal records.

Generated query input is loaded once and rep/index probe entries compare its
cached register; extension and some pricing calls still require restores.
Search text grows 2,296 to 4,215 bytes, frame reservation 216 to 296 bytes,
and executable `.text` grows 1,904 bytes. These are recorded costs; acceptance
rests on complete IPC improvement and control geomeans, not a pressure claim.
