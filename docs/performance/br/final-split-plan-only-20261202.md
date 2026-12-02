# Brotli final-split plan-only boundary, 2026-12-02

Status: measured boundary and first slice landed; the larger shared-planning
slice remains open. This follows the [deferred preferred
emission](deferred-preferred-20261127.md) adopted into main on December 2. It
is part of the three-codec functionality/performance goal, not a claim of
recovered latency.

## What the cascade actually materializes

`encodeEntropySplitCandidateWithReferenceRecorded` offers up to 24 candidates
to one `entropy_wire_selection.Owner`: the first slot (legacy split, counted
adaptive literal, adaptive command or adaptive distance), a distance-context
tree wire, six fixed literal splits, a second counted adaptive literal pass,
a joint literal context wire, five fixed command splits, six fixed distance
splits, a standalone adaptive distance wire and a combined adaptive
command+distance wire. Every `consider` goes through a test-only per-site
counter, the first slot records its kind, and the adaptive literal records
its outcome and the first failing eligibility clause at a fallback.

A temporary probe exposed the same counters through the public q8/window16
encode over all twelve Silesia 64 KiB prefixes, after the landed slice below:

| Corpus | Materialized | Won | Discarded | Adaptive literal fallback |
| --- | ---: | ---: | ---: | ---: |
| dickens | 3 | 3 | 0 | 0 |
| mozilla | 9 | 9 | 0 | 0 |
| mr | 17 | 11 | 6 | 0 |
| nci | 0 | 0 | 0 | 0 |
| ooffice | 0 | 0 | 0 | 0 |
| osdb | 3 | 3 | 0 | 0 |
| reymont | 3 | 3 | 0 | 0 |
| samba | 3 | 3 | 0 | 0 |
| sao | 3 | 3 | 0 | 0 |
| webster | 3 | 3 | 0 | 0 |
| xml | 0 | 0 | 0 | 0 |
| x-ray | 11 | 3 | 8 | 4 |

The cascade is lean: 55 materialized candidates of which 41 win, 14 are
discarded, and four corpora materialize nothing. The 993 losers counted in
the archived traces come from outside this cascade, in the feedback rounds,
the independent DPs and the context candidate group's alternates. The
earlier note's guess that the combined adaptive command+distance wire was
the dominant loser was wrong; it is never materialized on these inputs.

The 14 discards have two causes. mr's six are the legacy fixed-split
candidate in the first slot: `has_legacy_split` is true there, so the first
slot materializes a literal/command/distance block split for which no
counted path exists, and the second-pass adaptive literal then loses. x-ray's
eight are four adaptive literal fallbacks and four standalone adaptive
distance wires that beat the preferred and then lost to a later candidate.

## Landed slice: standalone adaptive distance compares before emitting

The counted adaptive distance path prepared every alternate literal context
without writing, but was selected only when the preferred shape carried
alternate contexts, and always emitted its selected plan. It now drops the
alternates requirement, takes an optional incumbent reference, and returns
null (releasing the prepared state) when the selected plan does not beat the
incumbent. The standalone site passes the selection's current reference; the
legacy split sites keep unconditional emission through a null incumbent.
The split candidate's wire options live in one shared helper.

| Fixture | Materialized | Won | Discarded |
| --- | ---: | ---: | ---: |
| mozilla | 9 | 9 | 0 |
| xray | 11 | 3 | 8 |
| nci | 0 | 0 | 0 |
| xml | 0 | 0 | 0 |

Wires are byte-identical. Focused Native/WASI 40/40 and the full Brotli
regression 1754/1755 (one skipped) pass. Commit `22223dd6`.

## Routing the remaining discards

The four x-ray adaptive literal fallbacks all fail the same eligibility
clause, `use_recent_distances and write_stream_prefix and final_meta_block
and metadata.len == 0`: those groups have a plain (non-recent-distance)
preferred, and the counted adaptive literal path requires recent distances.
The split shape itself is eligible. A first-slot deferral was built and
measured, never ran on any fixture or synthetic case (`deferred=0`
everywhere, because the counted literal always loses to the preferred at the
first slot), and was reverted rather than kept as an unexercised path.

Extending the prepared adaptive literal to plain-preferred groups is
x-ray-only on this corpus set (four materializations in one of twelve
inputs), and the non-recent writer also runs the `optimize_same_last_distance`
planner, which rewrites commands onto the implicit last-distance code. That
planner would have to be reproduced in the prepared module with the
materialized path as its oracle. It is recorded as a bounded, low-yield
slice, not the next one.

The larger remaining source inside the cascade is mr's legacy fixed-split
candidate. A counted path for fixed literal/command/distance block splits
needs a prepared model with per-block-type trees and split codes, which
`prepared_command_distance.supported` and both counted predicates today
exclude by requiring every split to be null. That is the shared planning
boundary the roadmap names, and it is worth more than the x-ray slice but
less than the upstream loop that produces the 993 losers. The next Brotli
performance slice should profile the feedback rounds, the independent DPs
and the context group alternates before extending the cascade further.

## Constraints carried forward

- Candidate order, strict ties, plain equality preference and the
  `ratioAtMost(…, 80)` early finish are unchanged.
- Quality, window, search budgets, feedback rounds and the candidate family
  are not reduced. No candidate is dropped to save time.
- Stats commit only after the winner's emission succeeds; a late emission
  error restores the group's initial checkpoint.
- Quota and physical OOM at every new allocation site clean up completely;
  a deferred slot releases its prepared state on every non-emitting exit.
- Whole-operation requested-heap and exact-cap measurements decide the
  accepted resource budget for a retained deferred slot.

## Gates before adoption

Focused Native/actual WASI contracts (identical wires on the gold fixtures,
per-site counters, deferred-slot cleanup, failpoints), the full Brotli
regression, then a fresh public whole-operation A/B on the twelve Silesia
64 KiB rows: every applicable row and control at least 0.98x, target GM at
least 1.03x with a confidence interval excluding parity. The historical
`0a673757` and pinned libbrotli rows remain separate direct diagnostics.
