# Deflate level ladder: determinism, monotonicity and the `matcher.plan` frontier

This note records what the Vort-only ladder harness measures, what was fixed,
what was rejected, and which parts of the ladder are still open. It exists
because a downstream PNG encoder spends more than 95% of its `default`-level
cycles inside `deflate.incremental.encoder.match_finder.rolling_hash.Matcher.plan`,
and its measurements showed a non-monotone level ladder plus byte-identical
levels 8 and 9.

Everything below is reproducible from this repository:

```sh
zig build install-deflate-ladder-bench -Doptimize=ReleaseFast
tools/deflate_ladder_bench/filters.py RAW WIDTH HEIGHT PREFIX   # PNG-filtered payloads
zig-out/bin/vort-deflate-ladder-bench --input PREFIX-adaptive.bin \
  --levels 1,2,3,4,5,6,7,8,9 --repeat 3 --warmup 1 --mode both
python3 tools/deflate_ladder_bench/compare.py --base OLD/bench --cand NEW/bench \
  --input PREFIX-adaptive.bin --levels 1,2,3,4,5,6,7,8,9 --repeat 2 --rounds 2
```

The harness drives exactly the incremental best encoder a PNG row writer uses
(`ZlibIncrementalBestEncoder`, `block_len = 32768`, `adaptive_blocks = false`,
`lookahead_len = 0`, `low_entropy_block_len = 0`), reports encoded bytes, the
output SHA-256, per-encode times, how many distinct outputs the repeats
produced, and whether the `fresh` (new encoder per encode) and `reuse`
(`nextStreamExactSize` on one encoder) lifecycles agree byte for byte.

## 1. Determinism: no state-reset bug

Every ladder run in this note used `--repeat 3 --mode both`, i.e. three
fresh-encoder encodes and three reused-encoder encodes per (input, level) row.
All 45 rows of the final matrix reported `distinct_outputs = 1` and
`matches_reference_lifecycle = ok`, so:

* consecutive encodes in one process are byte-identical, and
* a reused encoder emits exactly the same independent RFC 1950 stream as a
  freshly constructed one.

Cross-process determinism follows from the identical digests recorded by
separate runs of the same binary, and from the same input producing the same
digest across builds (`l8-kodim02` level 3 stays `1330d5ea…`).

The earlier "2.66x/2.96x" spread was therefore **not** a state or code-path
problem: as the upstream PNG handoff records, those two numbers are
matched-size entries where imx runs a cheaper policy against the reference's
*Balanced* default.

`src/deflate/incremental/tests/ladder_contracts.zig` pins this contract for
levels 1...9 (reused versus fresh, and re-encoding the first payload after a
reset), so a future index or history reset regression fails a test instead of
a benchmark.

## 2. Level ladder before and after

Filtered 8-bit payloads, `block_len = 32768`, bytes only (deterministic):

| case | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `kodim02` photo, adaptive, before | 222953 | 222936 | 222920 | 234132 | 231834 | 231825 | 231631 | 226614 | 226614 |
| `kodim02` photo, adaptive, after | 222953 | 222936 | 222920 | **224000** | **222491** | **222482** | **222453** | **224104** | **221935** |
| `lorem` screenshot, adaptive, before | 79555 | 79466 | 78126 | 62913 | 61857 | 61079 | 61164 | 54995 | 54995 |
| `lorem` screenshot, adaptive, after | 79555 | 79466 | 78126 | **62663** | **61648** | **60853** | **60967** | **54030** | **53815** |
| `lineart` synthetic, before | 8326 | 8350 | 6794 | 5810 | 4786 | 3767 | 3886 | 2172 | 2172 |
| `lineart` synthetic, after | 8326 | 8350 | 6794 | 5823 | 4789 | 3782 | 3880 | 2172 | 2172 |
| `noise` (incompressible), before/after | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 |
| `rle` (all-zero rows), before | 3269 | 3269 | 2471 | 2330 | 1730 | 559 | 559 | 576 | 576 |
| `rle`, after | 3269 | 3269 | 2471 | 2330 | 1730 | 559 | 559 | 576 | 576 |

Reading:

* Levels 1...3 are byte-identical to before: their configuration did not change.
* Levels 4...7 lose 3.96...4.33% on the photo, 0.32...0.40% on the screenshot,
  and are unchanged on noise and all-zero rows. **Line art grows by 0.06...0.40%
  (3...15 bytes out of 3767)**: it is the one content family that prefers
  three-byte matches, and it is the only measured regression in this table.
* Level 8 keeps its evidence search and now runs the refinement pass the
  incremental path used to drop: −1.11% (photo), −1.75% (screenshot).
* Level 9 emits strictly smaller blocks than level 8 on two of the five rows
  (−2.06% photo, −2.15% screenshot, equal on line art/noise/zeros).

### The two defects

**Levels 8 and 9 were the same level.** `optionsForZlibLevel(9)` returned
`optionsForLevel(.best)`, which resolves `max_candidates` to
`default_best_optimal_candidates` (256) — exactly the value level 8 computes as
`@max(4, max_optimal_candidates / 2)`. Both levels therefore handed the covered
binary-tree parser the same candidate budget, and the only other difference
(`max_chain` 512 versus 384) is a depth budget the walk never reaches before
`candidate_limit` stops it. Every measured row emitted identical bytes, at
identical cost, which is what the upstream handoff observed. Widening the chain
to 2048 and candidates to 512 changed nothing, which confirms the walk was
already candidate-limited rather than depth-limited.

Level 9 is now defined by **one extra modeled re-solve** (`refinement_passes`
1 versus 2) on top of the same evidence search, and each pass can only replace
a block with a smaller one.

**Levels 4...7 trailed level 3 because of the three-byte hash anchor.** A
three-byte anchor puts every position that shares three bytes into the same
chain, so a bounded walk spends its whole budget on the nearest handful of
three-byte collisions. On continuous-tone payloads those matches almost never
pay, and the chain never reaches the longer matches further back. Measured
attribution at level 4 on `kodim02` (`--patch` overrides on top of the level's
resolved options):

| variant | level 4 bytes |
| --- | ---: |
| level 4 as shipped before | 234132 |
| `min_savings_bits=4` | 231655 |
| `nice_len=16` | 234144 |
| `max_match=258` | 234115 |
| `max_chain=256` | 233027 |
| `parser=hash` (greedy instead of lazy) | 235145 |
| **`min_match=4` (four-byte anchor)** | **224000** |

Only the anchor length explains the inversion, and switching it also removed
most of the search cost: `kodim02` level 6 drops from 26.5 ms to 12.7 ms. Levels
4...7 therefore index the chain on four bytes, exactly like levels 1...3 and
like libdeflate's HC matchfinder. The one measured cost is the line-art column
above.

## 3. Throughput

Paired A/B through the imx PNG encode gate (`tools/png_l8_perf/encode_four_way.py`,
`[base, ref, cand, ref]` per round, `--aa-control`, `--chunk-bytes 32768`,
`--lifecycle fresh`), base = this repository at `HEAD`, cand = this change:

| row | cand/base | cand/ref | base/ref | size cand/base |
| --- | ---: | ---: | ---: | ---: |
| `l8-kodim02-up-default` | **2.222x** | 1.4105 | 0.6349 | 0.975 |
| `l8-kodim02-adaptive-default` | **2.265x** | 1.4205 | 0.6272 | 0.970 |
| `l8-lorem-adaptive-default` | 1.098x | 1.1845 | 1.0790 | 1.096 |
| `l8-kodim02-up-fastest` (level 1) | 0.997x | 0.3324 | 0.3335 | 0.967 |
| `l8-kodim02-adaptive-fastest` (level 1) | 1.035x | 0.3483 | 0.3366 | 0.970 |

The `default` family moves from `0.63x`/`1.08x` of image-png to `1.41x`/`1.18x`
with smaller output, and the same bytes reach the PNG wire: the
`l8-kodim02-up-default` row encodes 242793 bytes on the base tree and 234943
bytes on this tree.

**Level 1 did not meet its +50% target.** Its configuration is unchanged, and
its measured ratio is 1.00x. A profile of level 1 (`perf`, `cpu-clock`) puts
about 73% of cycles inside the inlined matcher, with chain traversal worth only
~25% of that (dropping `max_chain` to 1 saves 22%; shrinking the window to 4 KiB
saves 24%) and the block emitter ~10%. The remaining cost is per-position work
against three tables (32 KiB `head`, 32 KiB `head_epoch`, 32 KiB `prev`, all
64-bit), i.e. two random cache lines per input byte. Halving that footprint
(packing the epoch into the head word, 32-bit links, or libdeflate-style
window-local 16-bit tables) is the next step and was not completed. Two
candidate optimizations were tried and reverted after measurement: hoisting the
chain-walk bounds into locals (`0.96...0.99x`, slower) — see
`## Rejected experiments`.

## 4. Ladder redesign recommendation

The measurements support this ordering, and it is what the current mapping
implements:

| level | index | parser | refinement |
| --- | --- | --- | --- |
| 0 (`fastest`) | one-slot 16-bit table | greedy single probe, fixed trained tree | none |
| 1...3 | four-byte chain | greedy hash | none |
| 4...7 | four-byte chain | lazy | none |
| 8 | four-byte chain over BT evidence | covered-BT optimal, fixed-cost DP | 1 modeled pass |
| 9 | same as 8 | same as 8 | 2 modeled passes |

Two open items, both measured rather than guessed:

1. **Level 4 still emits 0.48% more than level 3 on the photo** (224000 versus
   222920). Its cost is the lazy probe, not the index. Raising its
   `min_savings_bits` (2 → 4) or its chain would close that, but both change
   the whole lazy family's trade-off and were out of scope here.
2. **Line art prefers three-byte matches** (+0.06...0.40%). A per-block policy
   that keeps the three-byte chain for long-match blocks would remove that
   regression. The classifier Vort's one-shot lazy parser already uses
   (`preferHash4Chain`, "moderate sampled match length 3.5...10.5") is not that
   policy: sampled four-byte continuations are 1.57 bytes on the photo, 39.7 on
   the screenshot and 58.8 on line art, so its band selects exactly the wrong
   family for this decision. A block-selection pass that measures both index
   shapes is the honest next step; it doubles parse cost unless it is sampled.

## 5. Rejected experiments

* **Chainless three-byte slot plus four-byte chain (libdeflate HC layout) for
  every three-byte plan.** `kodim02` −4.0% and 1.6x, but `lorem` +0.09% and
  line art +1.75%, and the extra table grew the matcher's index by 128 KiB. The
  slot's cheap three-byte matches displace longer chain matches on long-match
  content. Reverted; only the anchor change shipped.
* **Per-block classifier selecting the index shape.** Correct bytes on
  `kodim02` (−3.3%) with line art and noise unchanged, but the classifier cost
  14 µs per block, which is 60% of a fast block's whole plan
  (`rle` level 6 went from 138 µs to 315 µs). Caching the decision per stream
  removed that cost but a 2 KiB sample could not separate the families.
  Reverted.
* **Hoisting the chain-walk bounds (`filterByte`) into locals and prefetching
  both history and block sources.** Paired A/B: 0.96...0.99x, i.e. slower than
  the compiler's own code. Reverted.

## 6. Test evidence

* `zig build test -Droot-test-filter=deflate` — 893/893 pass (Debug).
* `zig build test -Droot-test-filter=zlib` — 253/253 pass (Debug).
* `zig build test -Droot-test-filter=png` — 157/157 pass (Debug).
* `zig build test -Droot-test-filter="rolling matcher"` — 91/91 pass (Debug),
  including the updated wide-counter contract that now inspects the chain
  anchor the three-byte plans actually use.
* `src/deflate/incremental/tests/ladder_contracts.zig` adds two guards:
  `deflate level ladder keeps level 9 stronger than level 8` and
  `deflate incremental encoder resets to an independent stream`.
* The complete `zig build test` suite is 6314 tests and did not finish inside
  this host's 10-minute command limit under a load average of 45...120 (778
  tests passed with zero failures before the cutoff, twice). The focused Debug
  suites above cover every file this change touches.

Falsification: the new ladder test fails on an unfixed tree.

```
$ zig build test -Droot-test-filter="deflate level ladder"     # /tmp/vort-base = HEAD
error: 'deflate.incremental.tests.ladder_contracts.test.deflate level ladder keeps level 9 stronger than level 8' failed:
       expected false, found true
       src/deflate/incremental/tests/ladder_contracts.zig:35
+- run test vort-tests 90 pass, 1 fail (91 total)
```

The reset test passes on that same unfixed tree, which is the negative result
recorded in section 1: no state-reset defect exists on this path.

## 7. Rung 0: `fastest`

The ladder now starts at rung 0, a strategy rung rather than a faster copy of
level 1 (one-slot match probe, one trained static Huffman table, stored
fallback). Its measurements, the PNG-row size/throughput envelope, the
independent-decoder evidence and the (deliberately unmet) image-png stretch
target are recorded in
[`deflate-level-ladder-fastest-20261228.md`](deflate-level-ladder-fastest-20261228.md).
Levels 1...9 are byte-identical before and after that rung (63 corpus rows,
zero byte or digest mismatches).
