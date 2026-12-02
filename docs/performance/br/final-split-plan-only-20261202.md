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
command+distance wire. Every `consider` now goes through a test-only
per-site counter, and the first slot records its kind.

On the four q8 64 KiB gold fixtures the cascade is small. Before any change:

| Fixture | First-slot kind | Materialized | Won | Discarded |
| --- | --- | ---: | ---: | ---: |
| mozilla | adaptive literal (counted, lost) | 10 | 9 | 1 |
| xray | adaptive literal (counted, lost) | 12 | 3 | 9 |
| nci | adaptive literal (counted, lost) | 0 | 0 | 0 |
| xml | adaptive literal (counted, lost) | 0 | 0 | 0 |

The standalone adaptive distance wire (site 22) was 10 of mozilla's and 8 of
xray's materializations. The combined adaptive command+distance wire (site
23) was never materialized on these fixtures, so the earlier note's guess
that it was the dominant loser was wrong. The 993 losers counted in the
archived traces come from outside this cascade: feedback rounds, the
independent DPs and the context candidate group's alternates.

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

## Next boundary: the first slot's materialized fallback

xray's remaining eight discards are four first-slot adaptive literal wires
and four standalone adaptive distance wires. A per-condition attribution of
the first slot shows the four adaptive literal fallbacks all fail the same
eligibility clause: `use_recent_distances and write_stream_prefix and
final_meta_block and metadata.len == 0`. These are groups whose plain
(non-recent-distance) preferred won the context group, so the split
cascade's baseline carries `use_recent_distances = false`, and the counted
adaptive literal path requires recent distances. The split shape itself is
eligible (eight block types, within bounds).

A deferral of the first slot was built and measured: hold the prepared
adaptive literal, raise the selection's reference bar, emit only if no later
candidate takes ownership. On every gold fixture and synthetic group case
the counted literal lost to the preferred at the first slot (`deferred=0`
everywhere), so the deferral never ran and was reverted rather than kept as
an unexercised path. The four standalone adaptive distance discards on xray
are candidates that beat the preferred but lose to a later wire; with the
landed slice they already return null when they lose to the incumbent.

The real fix for the first slot is a prepared adaptive literal that encodes
without the recent-distance cache, so a plain-preferred group can count its
adaptive literal plan instead of materializing it. `PreparedAdaptiveLiteralStrategy`
currently assumes `recentDistance` and `pushDistance` are in play; the
extension must keep the existing recent-distance path byte-identical and add
the non-recent variant as a separate strategy or a comptime switch, with the
materialized path as its differential oracle.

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
