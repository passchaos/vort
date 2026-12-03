# q8 stage profile on the current source, 2026-12-02

Status: measurement; no encoder change. Source `d528097b`, public
`encodePlannedStreamWithOptionsAlloc` at q8 / generic / explicit window 16,
twelve Silesia 64 KiB prefixes, three rounds each, ReleaseFast,
`x86_64-linux-gnu`, `skylake+pku+sgx`, Intel Core i7-10700K, CPU 2 affinity,
one codec thread. The instrumented profile call is compared against the
ordinary public encode after every round (`wire_equal` on all 36); it is not a
throughput sample. Raw events are in `stages.json.xz`; `summary.json` holds
the per-corpus and aggregate shares.

## Where q8 time goes now

| Stage | Share of outer | Events per corpus-round |
| --- | ---: | ---: |
| context_proposals | **32.5%** | 8.6 |
| optimal_parse | **24.6%** | 3.0 |
| wire | **14.6%** | 21.7 |
| split_planning | 9.9% | 8.6 |
| evaluate | 8.3% | 48.5 |
| other | 5.9% | 15.0 |
| lazy_parse | 2.1% | 1.0 |
| distance_parameters | 1.0% | 1.0 |

The [November 3 profile](q8-stage-profile-20261103.md) had context proposals
at 17-22% across all inputs. On the current source it is above 50% on four
corpora (mozilla 52.9%, ooffice 53.0%, osdb 50.6%, sao 50.2%), which is the
largest single shift since then. Three distinct bottlenecks remain by content:

| Corpus type | Corpora | Dominant stage |
| --- | --- | --- |
| structured binary | mozilla, ooffice, osdb, sao | context_proposals 50-53% |
| text | nci, xml, reymont, mr | optimal_parse 31-74% |
| copy-heavy binary | x-ray | wire 49.5% (50 wires per round) |

The 21.7 wires per corpus-round confirm the cascade finding: only about five
reach the final split cascade, so the rest are materialized upstream in the
context group and feedback rounds.

## Inside context_proposals

The stage is `literal_context_split.chooseProposalsCore`: one histogram
analysis, a workspace lookup, a baseline tree cost, then one search per RFC
context mode. Analysis, lookup and baseline are negligible (under 3 ms per
corpus over 24 calls). The four mode searches are the whole cost: mozilla
spends 156 of 160 ms in them, ooffice 218 of 223 ms. The workspace cache
reuses 6-9 of every 24 searches; the rest run in full.

Which mode produces the retained proposal, over every non-cached search:

| Mode | Slots won (of 603) | Savings carried |
| --- | ---: | --- |
| LSB6 (mode 0) | **6** | ~0 (all on nci) |
| MSB6 (mode 1) | 126 | 528k bits |
| UTF8 (mode 2) | 351 | 1,183k bits |
| Signed (mode 3) | 120 | 2,226k bits (x-ray 1,981k) |

LSB6 wins about one slot in a hundred and carries no measurable savings, yet
its search costs 20-63 ms per corpus, roughly a quarter of the stage. That is
the next Brotli performance slice: bound the LSB6 search so it runs only when
it can beat the best proposal the other modes produced.

## Tried and reverted: search LSB6 last

The mode loop was reordered to 1, 2, 3, 0 so LSB6's cutoffs and cluster
trials prune against the other three modes' incumbents, with a tie-winning
final retain for LSB6 to reproduce the original "earlier mode wins an exact
tie" rule. The result is provably and measurably unchanged: all twelve wires
byte-identical, full Brotli regression 1,754/1,755. The gain is not worth
the reorder. context_proposals fell 1.6% (1,310 to 1,289 ms over 36
corpus-rounds) and outer time moved within noise. LSB6's own search dropped
11% and cold tree scores fell 20%, but modes 1-3 each lost a weak incumbent
and ran 2-4% slower. Reverted; the source is unchanged.

## Why the cluster search does not prune harder

The cluster search is 880 ms of the stage's 1,310 ms. Its only lower bound
is the context-map declaration cost, checked after every k-means round has
already run; `cluster_maps_pruned` is zero on every corpus. The partial-sum
scorer then cuts 53% of scored trials short (7,821 of 14,655 misses), but
the remaining cost is spread across exact scoring (521 ms), k-means
assignment (224 ms), trial init (74 ms) and cost preparation (56 ms), with
136,644 tree-score calls of which 46,965 are cold Huffman builds. A tighter
threshold cannot reach the k-means rounds, and the scoring phase is already
partially pruned, which is why a stronger incumbent for LSB6 bought so little.

## Where the wires come from

Attributing every wire event to its parent stage:

| Parent stage | Wires | Exclusive ms | Per corpus-round |
| --- | ---: | ---: | ---: |
| preferred_context | 402 | 390 | 11.2 |
| other (under split_planning) | 87 | 89 | 2.4 |
| other (under other) | 168 | 73 | 4.7 |
| split_planning | 114 | 33 | 3.2 |
| distance_parameters | 9 | 4 | 0.2 |

Two thirds of wire time is the context group's plain baseline under
`preferred_context`. That one was already tried as a counted path on
November 3 and reverted at 1.0102: plain counting costs about the same as
its physical emission, and a winning plain adds a second emission pass. It
is cost-optimal as a materialization and should not be deferred again. The
final split cascade is the 114 wires under `split_planning`; the rest is the
feedback rounds and the short-match loop.

## optimal_parse: the index is not the cost

The q8 route parses each input twice with the same match-finder
parameters: `optimalPlanAlloc` with default costs, then
`optimalPlanAllocWithCostModelBounded` with the feedback model. The
[structural note](q8-structural-followup-20261126.md) proposed sharing a
four-anchor predecessor index between them. Two facts close that route.

First, the two parses do not build the same index. The first builds the
compact three-byte-anchor index through `buildOptimalCompactHashIndex`; the
second builds `modeled_index.Index` with a four-byte anchor. Sharing means
changing one parse's candidate set, which is a quality trade, not a
wire-preserving slice.

Second, the index is not where the time goes. A probe on the 64 KiB
prefixes, ReleaseFast, CPU 2, measures the four-anchor index build alone
against the full bounded modeled parse:

| Corpus | Index build | Modeled parse | Index share | First parse |
| --- | ---: | ---: | ---: | ---: |
| nci | 77 us | 14,159 us | 0.5% | 16,564 us |
| xml | 78 us | 12,584 us | 0.6% | 14,469 us |
| reymont | 82 us | 9,511 us | 0.9% | 10,130 us |
| mozilla | 78 us | 7,022 us | 1.1% | 8,112 us |
| x-ray | 85 us | 2,245 us | 3.8% | 2,304 us |

The DP walk is 96-99.5% of a parse. Sharing the index would recover about
one percent of optimal_parse at best, far below the gate, and only by
trading candidates. The next optimal_parse slice has to target the walk
itself: chain traversal, candidate extension and cost evaluation, where the
twenty-five percent of q8 time actually is.

## optimal_parse: inside the DP walk

`tools/br/optimal-search-probe` with the q8 parameters (window 16 KiB,
max chain 128, 64 candidates, nice length 192) profiles the production
bounded modeled walk through a new
`optimalPlanAllocWithCostModelBoundedProfiled` twin. The earlier probe
entry passed `enable_prefix_bound = false`, so its zero bound rejections
described the unbounded path, not the one q8 runs.

| Corpus | Search | Chain nodes | Bound rejections | `matchLength` calls | Length choices | Budget stops |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| nci | 19.5 ms | 3.26 M | 2.83 M | 418 K | 2.50 M | 45,870 |
| xml | 16.3 ms | 2.76 M | 2.50 M | 231 K | 2.26 M | 23,589 |
| reymont | 10.9 ms | 1.73 M | 1.51 M | 174 K | 403 K | 15,588 |
| mozilla | 7.4 ms | 1.05 M | 953 K | 76 K | 4.56 M | 11,909 |

The bound works: it rejects 87% of chain nodes before `matchLength`, and
the bounded search is about 20% faster than the unbounded one on nci. What
remains is the chain walk itself. At 3.26 M nodes for 64 KiB the DP visits
about fifty candidates per position, and at roughly six nanoseconds per node
the traversal is the whole stage. Budget stops on 45,870 of 65,536 positions
mean most positions walk the full candidate budget.

That is the structural limit of this candidate budget: the per-node work is
already a chain step, a distance check, a four-byte prefix compare and a
bound lookup, and 87% of nodes go no further. Going faster means visiting
fewer nodes, which is a quality trade (a lower chain or candidate budget) or
a different match finder, not a tighter loop. The probe's `modeled = 2` mode
now exposes the bounded walk for any future change to measure against.

## The candidate budget's measured operating point

Because the DP walk is at its structural limit for the q8 budget, the one
remaining lever is the budget itself. Halving `max_candidates` from 64 to
32 in the q8 schedule, everything else unchanged, measured on the twelve
Silesia 64 KiB prefixes at ReleaseFast, CPU 2, six interleaved pairs:

| Corpus | Wire at 64 | Wire at 32 | Size | Time at 64 | Time at 32 | Speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| nci | 4,206 | 4,264 | +1.38% | 220 ms | 176 ms | 1.256 |
| xml | 4,407 | 4,470 | +1.43% | 212 ms | 178 ms | 1.196 |
| mr | 15,438 | 15,554 | +0.75% | 424 ms | 389 ms | 1.094 |
| reymont | 17,128 | 17,261 | +0.78% | 246 ms | 226 ms | 1.079 |
| webster | 19,555 | 19,623 | +0.35% | 266 ms | 254 ms | 1.050 |
| samba | 18,744 | 18,765 | +0.11% | 273 ms | 266 ms | 1.036 |
| dickens | 22,367 | 22,405 | +0.17% | 287 ms | 282 ms | 1.019 |
| mozilla | 13,924 | 13,924 | 0.00% | 378 ms | 368 ms | 1.019 |
| ooffice, sao, x-ray | unchanged | unchanged | 0.00% | | | 1.004-1.007 |
| osdb | 25,418 | 25,424 | +0.02% | 326 ms | 327 ms | 1.000 |

Equal-row speedup GM **1.061x** for a mean wire growth of **0.42%** and a
maximum of **1.43%**. The trade is concentrated on text, where the parse
dominates and the dropped candidates were sometimes the better match; the
binary corpora are unchanged in size and barely faster.

This is a quality trade, not an optimization: the repository's default bar
admits no ratio regression, and no Brotli ratio budget is defined that
would absorb it. It is recorded as a measured operating point, not adopted.
If a speed-first q8 tier is ever wanted, 32 candidates buys six percent at
under half a percent of size; the current schedule keeps 64.

## Constraints for the next slice

- A per-tree payload lower bound in the style of `suffixPayloadBounds`
  (integer floor and weighted Shannon over each trial's final histograms,
  plus `treeHeaderLowerBound`) applied before the exact scorer could cut the
  521 ms scoring phase. It must be a true floor under the same tree score;
  the exhaustive `chooseProposalsReference` stays the oracle.
- Reducing the 22 trials per mode (11 tree counts x 2 seeds) is a quality
  trade unless the dropped trials provably never win; measure it as one.
- Wires on all twelve corpora must stay byte-identical, or the change must be
  declared as a quality trade and measured as one. No candidate family is
  dropped to save time.
- Gates: focused Native/WASI literal-context contracts, the full Brotli
  regression at 1,754/1,755, then a fresh public whole-operation A/B with
  every row at least 0.98x and target GM at least 1.03x with a confidence
  interval excluding parity.
