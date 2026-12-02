# Brotli final-split plan-only candidate, 2026-12-02

Status: design boundary for the next q8 slice; no implementation or timing.
This follows the [deferred preferred emission](deferred-preferred-20261127.md)
adopted into main on December 2. It is part of the three-codec
functionality/performance goal, not a claim of recovered latency.

## What the adopted slice leaves on the table

`encodeFinalCommandCandidateGroupRecorded` runs two candidates per immutable
command group. The preferred candidate (context-selected) is now prepared and
emitted only when the entropy split loses. The entropy split candidate is
still materialized in full by
`encodeEntropySplitCandidateWithReferenceRecorded`: literal block split
proposals, adaptive literal split, joint literal context split, symbol
splits (command and distance, with adaptive variants), then a complete wire.
When the preferred wins, that whole split wire is discarded.

The frozen deferred-preferred campaign measured 1.0147x against `d5d9d8aa`
with identical wires. The archived 36 current-source traces count 1,029
complete outputs of which 993 are losers; wire emission is 16.50% of outer
diagnostic time. The preferred view removes one materialization per group.
The split candidate is the remaining materialized loser in every group where
the preferred wins, and the q8 route is still 3.04x slower than historical
`0a673757` for 0.957x wire size.

## Boundary

Two split shapes already have plan-only paths. `encodeCountedAdaptiveLiteralCandidateRecorded`
prepares a `prepared_adaptive_literal.Prepared`, reads `state.wire_len`,
compares it with the incumbent through `preferReferences`, and returns null
without writing when the candidate loses. `encodeCountedAdaptiveDistanceContextsRecorded`
does the same through `prepared_adaptive_distance` for a standalone adaptive
distance split with alternate literal contexts.

The gap is the **combined adaptive command+distance split**. Both counted
eligibility predicates exclude it: `countedAdaptiveLiteralSupported` requires
`adaptive_command_split == null and adaptive_distance_split == null`, and
`countedAdaptiveDistanceSupported` requires `adaptive_command_split == null`.
When `has_adaptive_combined` is true, the candidate falls to
`encodeEntropySplitWireCandidateInternalAllocRecorded`, which materializes a
complete wire through `encodeCommandPlanWithOptionsAllocRecorded` and then
materializes up to three alternate-context wires and a plain-literal wire
beside it. The source comment records that this combined candidate beat the
legacy split wire in every measured planned-q9 call, so it is the shape that
most often reaches selection against the prepared preferred, and today it is
always materialized whether or not it wins.

Give the combined split a plan-only mode that computes its exact wire size
from the same plans the emitter consumes, without writing bytes:

- literal split plan, adaptive literal plan, joint literal context plan and
  symbol split plans are already cached by `SplitPlanOwner` and reused;
- `prepared_adaptive_distance.Prepared` already retains command symbols,
  distance encodings, command and distance trees and the distance split code
  for one adaptive distance split; the combined shape additionally needs the
  command split code, per-command-block-type command trees or their context
  map, and the command split header bits;
- the plan must retain the finalized histograms, tree kinds, code lengths,
  block counts, block-count code lengths, context mode, and each block's
  exact header and payload bit counts, with independent byte rounding per
  metablock section;
- the size it reports must equal the emitted wire length bit for bit. The
  existing emitter stays the differential oracle: every plan-only size is
  checked against a materialized wire in tests before the materialized path
  is removed from production.

Selection then compares the preferred reference with the split plan's exact
size under the existing `preferReferences` order and strict ties. Only the
winner emits: the preferred through its prepared view, the split through the
existing emitter fed by the retained plan. The loser releases its plan
without ever owning wire bytes.

## Constraints carried forward

- Candidate order, strict ties, plain equality preference and the
  `ratioAtMost(…, 80)` early finish are unchanged.
- Quality, window, search budgets, feedback rounds and the candidate family
  are not reduced. No candidate is dropped to save time.
- Stats commit only after the winner's emission succeeds; a late emission
  error restores the group's initial checkpoint, as the deferred preferred
  path already does.
- Quota and physical OOM at every new allocation site clean up completely;
  the plan-only mode must not allocate wire-sized buffers.
- Whole-operation requested-heap and exact-cap measurements decide the
  accepted resource budget for the retained plan.

## Gates before adoption

Focused Native/actual WASI plan-only contracts (size equals wire for every
split shape, winner/loser cleanup, failpoints), the full Brotli regression,
then a fresh public whole-operation A/B on the twelve Silesia 64 KiB rows:
every applicable row and control at least 0.98x, target GM at least 1.03x
with a confidence interval excluding parity. The historical `0a673757` and
pinned libbrotli rows remain separate direct diagnostics.
