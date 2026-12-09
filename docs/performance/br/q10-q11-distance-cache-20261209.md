# Brotli q10/q11 distance-cache experiments, 2026-12-09

The [matched-quality size note](q10-q11-size-20261208.md) shows the q11
wire is 4.0% larger than libbrotli and that the gap is parser match density:
on `x-ray` 16 KiB q11 Vort emits 310 commands / 1,601 match bytes / 0 short
distances, libbrotli 1,271 / 4,199 / 371. This note records two attempts to
move that metric and the structural finding behind them.

## Why the cache matters

libbrotli's HQ DP stores, for every position, the last four distances of the
best path (`posdata.distance_cache`) and the chosen short code
(`ZopfliNode.dcode_insert_length`). Its HQ match finder also scans the last
64 bytes for matches as short as two bytes (`FindAllMatches`, `best_len`
starts at 1). Vort's backward optimal DP has neither: `OptimalCostModel`
prices every copy by its explicit distance, and the match index hashes three
bytes with `min_match = 4` in the quality path.

## Experiment 1: state-free distance-frequency bonus

Added a modeled candidate that discounts the seed plan's four most frequent
distances by up to two bits, then re-plans and keeps the result only if the
complete wire is smaller.

Result on `x-ray` 16 KiB q11: the seed plan's top distances occur only 3-4
times each (d=6 n=4, d=4 n=4, d=3798 n=4, d=12 n=3); the re-plan had 315
matches with only 14 reusable recent distances, below the writer's 64-hit
threshold, and its wire was 10,515 bytes against the retained 10,513. The
final size stayed at **10,511**. The state-free prior cannot create cache
residency when the seed plan has almost no distance reuse. Rejected.

## Experiment 2: minimum copy length 3

Lowered the q10/q11 optimal `min_match` from 4 to 3 (the lz77 format minimum;
two-byte copies would also need a wider hash). This also selects the
unbounded modeled path because the bounded path requires `min_match == 4`.

Measured q11 sizes, baseline -> min_match 3:

| Row | Baseline | min_match 3 | Delta |
| --- | ---: | ---: | ---: |
| `x-ray` 4 KiB | 2,658 | 2,740 | +3.1% |
| `x-ray` 16 KiB | 10,511 | 10,477 | -0.3% |
| `x-ray` 64 KiB | 39,217 | 40,813 | +4.1% |
| `mozilla` 16 KiB | 4,264 | 4,232 | -0.8% |
| `mozilla` 64 KiB | 13,906 | 13,906 | 0.0% |
| `mr` 16 KiB | 4,039 | 4,056 | +0.4% |
| `mr` 64 KiB | 15,159 | 15,166 | +0.05% |
| `dickens` 64 KiB | 22,352 | 22,406 | +0.2% |
| `webster` 64 KiB | 19,541 | 19,531 | -0.05% |

Mixed and net negative; three-byte copies displace better long-match parses
under the current cost model. Rejected.

## Experiment 3: cache-aware lazy seed model

The quality path already builds its lazy seed with `recent_distances`
enabled, and that seed is cache-friendly: on `x-ray` 16 KiB q11 its command
stream has 199 reusable recent distances, well above the writer's 64-hit
threshold. Feeding that seed into the entropy model (including the repcode
bonus) and re-planning with the modeled optimal DP produced a 10,513-byte
candidate, two bytes above the 10,511-byte non-cache plan. The cache-aware
lazy seed wire itself is 10,845 bytes; its cache advantage does not offset
the optimal parser's longer-match advantage, and the heuristic chain cannot
move the final size. Rejected.

## Experiment 4: distance alignment post-pass

A post-pass walked the modeled plan forward with the writer's distance
history and, for every copy, tried to replace its regular distance with the
cheapest short-code distance that still matched the full copy length at the
same position (all 16 cache-derived distances, including the +/-1..3
variants). Command boundaries and lengths were unchanged, so the wire writer
re-encoded only the distance.

On `x-ray` 16 KiB q11 the pass made **zero replacements**: none of the 309
copies has a full-length match at any cached distance at its position. The
chosen copies are long-range and have no same-length short-distance
equivalent, so re-encoding distances cannot create the reference's 371 short
codes. The parser must choose different matches; a post-pass is too late.
Rejected.

## Experiment 5: hinted distance edges in the backward DP

The modeled optimal DP gained optional per-position hint distances: a
cache-aware forward parse (the quality path's lazy seed) supplies one
distance per copy position, and the DP relaxes that edge with a configurable
discount (two and four bits were tried) while keeping its normal chain
candidates. The intent was to let the backward plan adopt cache-resident
matches without carrying the cache itself.

On `x-ray` 16 KiB q11 the hint plan used 313-314 matches (the lazy seed has
3,001 hint positions) and its wire was 10,514-10,517 bytes against the
10,511-byte plan; the final size never moved, and the wire still had zero
short-distance codes. The writer's cache state depends on the whole chosen
path, which the backward DP cannot observe; a per-position hint cannot make
the chosen distances cache-resident. Rejected.

## Experiment 6: forward cache-aware DP prototype

A new forward shortest-path planner was implemented as a candidate generator:
predecessor hash chains, a four-entry distance cache stored per position,
short-code pricing for cache hits, relaxation of every copy length per match
(the reference HQ shape), a short-distance scan over the last 64 positions
with a three-byte minimum, and an optional per-copy command-entropy charge
learned from the seed plan.

Measured on `x-ray` 16 KiB q11 (final wire always the 10,511-byte backward
plan):

| Variant | Matches | Candidate bytes |
| --- | ---: | ---: |
| chain only, longest length per match | 314 | 10,521 |
| chain only, all lengths | 314 | 10,521 |
| + short-distance scan (min 3) | 621 | 10,625 |
| + per-copy command entropy | 386 | 10,665 |

The dense forward plans encode larger under Vort's model even though they
choose many more short copies; the seed-derived literal/length/distance prices
are calibrated for the sparse long-match parse and do not make the dense parse
pay. Encode time also rose to about 2.6 s for 16 KiB. Reverted.

## Experiment 7: self-consistent forward model rounds

The forward cache-aware planner was re-run with its own entropy model: round
1 used the backward seed model, round 2 used a model built from round 1's
commands, and round 3 used round 2's. Each round's complete wire was
arbitrated against the existing candidates.

`x-ray` 16 KiB q11:

| Round | Matches | Candidate bytes |
| --- | ---: | ---: |
| 1 (seed model) | 386 | 10,665 |
| 2 (self model) | 737 | 10,597 |
| 3 (self model) | 1,025 | 10,543 |

The dense parse converges toward the sparse plan (10,511) but never beats it,
and the reference remains 9,326. On `mozilla` 16 KiB, `mr` 64 KiB and
`dickens` 64 KiB the final size was unchanged and encode time roughly
doubled. Reverted.

This narrows the remaining q11 gap to the writer-side entropy and context
model on dense plans: the cache-aware parser and short matches can be built,
but Vort's current literal/command/distance context costs do not make the
dense wire smaller. The next Brotli quality work should improve the entropy
model on dense command streams before another parser change.

## Structural finding and next step

The parser state alone is not sufficient, and neither is a self-consistent
parser model: the dense forward plans converge to within about 0.3% of the
sparse plan but never beat it, while the reference is 12% smaller. Closing the
q11 gap therefore needs the writer-side entropy and context model to reward
the dense command stream (joint command/literal-context/distance-context
costs), not another parser-only change. That is a multi-turn project; until it
exists, the sparse backward plan remains the best q11 wire.

No code change accompanies this note.

## Controlled writer follow-up

The [fixed-command study](wide-split-command-rewrite-20261209/README.md)
now isolates the reference command stream directly. On `x-ray` 16 KiB q11,
Vort emits 10,466 bytes from those commands, versus the reference's 9,326.
Retaining the reference's complete temporal/context literal plan reduces this
to 9,557, and enabling its postfix-distance parameters with that joint plan
reduces it to 9,486. The reference uses ten literal block types and 22 trees;
the automatic Vort rewrite uses eight types and eight trees. This directly
supports prioritizing temporal/context plan generation. It does not remove
the separate parser gap: the reference also contains 102 two-byte LZ copies,
which the earlier minimum-three-byte experiments did not exercise.
