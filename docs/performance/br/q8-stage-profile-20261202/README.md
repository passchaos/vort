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

## Constraints for that slice

- Modes are searched in order 0, 1, 2, 3 and `retainBetter` keeps the earlier
  mode on a tie, so reordering the loop changes proposals. A bound must skip
  LSB6's search without reordering, or the tie rule must be reproduced exactly.
- The bound must be an upper bound on LSB6's savings under the same tree
  score the search uses; a loose bound only wastes time, a wrong one changes
  wires. The exhaustive `chooseProposalsReference` stays the oracle.
- Wires on all twelve corpora must stay byte-identical, or the change must be
  declared as a quality trade and measured as one. No candidate family is
  dropped to save time.
- Gates: focused Native/WASI literal-context contracts, the full Brotli
  regression at 1,754/1,755, then a fresh public whole-operation A/B with
  every row at least 0.98x and target GM at least 1.03x with a confidence
  interval excluding parity.
