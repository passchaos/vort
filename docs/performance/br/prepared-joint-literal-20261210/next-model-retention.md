# Next slice: retain joint models before expanding search

Design only, 2026-12-10; no new default policy or measured gain is claimed.
Current prepared-joint acceptance remains governed by [README.md](README.md).
The local upstream inspected was `~/Work/brotli` at
`558fc647cdaf391228d614ca85f711e02e4e583b`.

## Retain the model with the existing policy

[`literal_joint_context_split.zig`](../../../../src/br/encoder/literal_joint_context_split.zig)
scores trees and chooses a context-map encoding, but returns only the plan.
The prepared writer subsequently recollects literal frequencies, rebuilds
trees and chooses the map again. Introduce a cohesive `joint_context/model.zig`
owner containing the plan, winning alphabets/lengths, literal payload bits and
encoded map. Preserve the existing mode objective, seeds, order and strict ties.
Only fully scored winners may populate the cache; pruned costs are insufficient.

Let preparation consume this model and borrow matching command/distance state.
Literal models may cross distance trials; complete wire lengths may not.
Headers, switches, extras and final alignment remain in exact counting.
Prove unchanged public/generic-oracle wires and fewer tree/map preparations
before independently introducing a deeper search policy.

## Add temporal16 as a separate bounded proposal

Keep baseline8 unchanged. The [earlier screen](../joint-model-screen-20261210/README.md)
combined temporal16, empty-cluster exclusion and similarity seeds; neither its
x-ray gains nor mr/ooffice regressions isolate the temporal budget's effect.
Run a temporal-only experiment separately from reproducing the mixed variant.

Collect literal bytes plus four context values once per immutable command
group, using original input history including copied bytes. A flattened literal
stream cannot reconstruct those contexts. Both policies may share this evidence
and sequential scratch; different temporal assignments need different histograms.
Extend [`split_plan_reuse.zig`](../../../../src/br/encoder/split_plan_reuse.zig)
with stable policy-keyed slots, including null and admission-refusal results.
Keys need input/command identity, both policy configurations and source-plan
identity. Keep the existing plan-owner cap; charge model retention separately.

Locally strict comparison does not preserve the old global tie winner.
An extra candidate can beat the current incumbent and tie a later legacy
candidate. Appending after old entropy candidates only fixes that subgroup.
For complete public-wire preservation without a size gain, keep legacy search
unaffected and let the extra result challenge its final winner with strict `<`.
The alternative needs explicit legacy-first priority at every outer selection.

## Two useful upstream invariants

- `metablock.c:BrotliBuildMetaBlock` retains histogram/map results for encoding.
  `cluster_inc.h:BrotliHistogramRemap` rebuilds from immutable source histograms
  and final assignments, followed by canonical `BrotliHistogramReindex`.
  Keep evidence, assignment and final model as distinct Vort objects.
- `block_splitter_inc.h:SplitByteVector` reuses buffers across assignment/rebuild
  passes. `BrotliClusterHistograms` uses 64-histogram batches and bounded pair
  storage. Apply bounded workspace reuse without importing another algorithm.

## Resource estimates and required proof

These x86-64 source-layout estimates are **unmeasured**, for at most 65,536
literals, 16 types and 64 trees; helper storage and stack are excluded.

| Component | Estimated requested bytes |
| --- | ---: |
| Literal plus four-context evidence | `5L`, at most 320 KiB |
| Temporal16 direct scratch | `17L + 24,976`, at most about 1.086 MiB |
| Joint16 direct scratch | about 1.373 MiB, about 655 KiB above joint8 |
| One 64-tree alphabet/length model | about 48.5 KiB |
| One block/mode/map plan | `5B + 65T` |

Block count `B` can exceed type count `T`; structurally `B <= L`. Map tokens,
split-code storage and descriptors require additional accounting. A proposed
256 KiB model-owner cap is an admission policy, not proof every pair fits.

The existing `scratch_budget_bytes` is upfront arithmetic admission, not a
scoped live-allocation cap. Its direct auxiliary arrays need `5*C + 9*T`, not
`3*C + 2*T` (2,160 B omitted at T=16); map scoring has additional temporary
allocations. The outer [total-budget allocator](../../../../src/br/encoder/total_budget/state.zig)
still enforces the actual hard requested-heap cap. A separate narrow fix should
use checked `@sizeOf` sums, document direct-scratch scope and test rejection
before allocation at threshold−1. Do not call that a complete scratch hard cap.

Validate old-only exact wires, global ties, cache/refusal/reset isolation,
copy-history contexts, count/emit parity, every ownership/OOM boundary, total
budget errors and native/WASI layouts. Record collection, planning, tree-build
and emission counts. Require the complete matrix including mr/ooffice controls.
