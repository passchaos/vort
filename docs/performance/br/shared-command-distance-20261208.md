# Brotli q8-q11 shared command/distance preparation, 2026-12-08

## Observation

From q8 on, the enhanced meta-block candidate is encoded in up to three
forms (plain literal, adaptive literal split and, at q10/q11, the joint
literal entropy plan). Each form calls `encodePlannedMetaBlockCandidate`,
which re-runs the command/distance counting and tree preparation for the same
immutable command stream. The 2026-12-05 repair records about 7% more
instructions at q8 and q9 for this reason, and names sharing the command and
distance preparation as the next step.

## Why the existing cache does not cover the forms

`prepared_command_distance.Prepared` already caches command frequencies,
alphabets, lengths, encoders and distance frequencies for one immutable
command group. Its `supported` predicate returns false when any of
`literal_split`, `adaptive_literal_split` or `literal_entropy_plan` is set,
which is exactly what distinguishes the three q8-q11 forms. The cache key
itself contains only command/distance fields, so the key would match; the
predicate, not the key, is the blocker.

The writer's `common_ready` path copies the cached command and distance
counts but still walks every command to collect literal frequencies,
including context-candidate frequencies. The adaptive literal block
frequencies and the joint literal entropy plan are collected on separate
paths, so simply relaxing `supported` would skip the per-form literal state
and change the wire.

## Current smoke baseline

`zig build run-br-planned-encode-bench` on the built-in samples, ReleaseFast
for `skylake+pku+sgx`, one thread, quality 8:

| Sample | Vort MiB/s | libbrotli MiB/s | Vort/reference | Vort bytes | Reference bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| `source32k` | 46.70 | 45.78 | 1.020 | 8,091 | 7,205 |
| `records_q8` | 83.91 | 67.22 | 1.248 | 4,354 | 3,117 |

The three-form overhead is already inside these times. The source row is close
to parity, so recovering even part of the repeated command/distance
preparation can move it below 1.0; the records row is dominated by its size
gap, not by the preparation.

## Second blocker: the planned writer's final state

`Prepared.supported` also returns false when `options.final_wire_state` is
set, and `encodePlannedMetaBlockCandidate` always sets it to the candidate's
wire state. The prepared cache therefore cannot serve the planned writer even
after the literal fields are relaxed.

The final wire state (`output_pos` and `last_distances`) depends only on the
command stream and distance parameters, not on the literal plan, so the
planned-writer cache can store it during the first form's counting pass and
assign it on a hit. This is a separate contract from the context-candidate
cache, which leaves `final_wire_state` null.

The command and distance split options are also excluded by `supported`.
A full sharing design must either cache the per-block split frequencies or
scope the first increment to blocks without command/distance splits.

## Third blocker: the forms carry command/distance splits

A narrow `supportedForPlannedWriter` predicate that allowed the literal
options and `final_wire_state` but kept the command/distance split exclusions
was implemented and passed 75 focused decode tests. The joint-literal test's
planned options carry command/distance splits, so the cache still did not hit
(the test-only counter stayed zero). The q8-q11 forms therefore need the
per-block split frequencies, alphabets, lengths and encoders cached as well,
not only the single-table counts.

The split path already uses six regions for command and distance
(`candidate_count + 1`). Caching its frequencies alone adds about 17 KiB for
commands and 2 KiB for distances, plus alphabets, lengths and encoders. This
belongs in encoder state or the heap, not in another large stack local on the
wasm path.

## Call-site distinction

The three-form comparison lives in `considerPlannedMetaBlockCommands`. The
ratio planner's joint literal candidate is built by
`encodeEntropySplitWireCandidateInternalAllocRecorded` through
`splitCandidatePrimaryOptions` and calls the writer directly, so the
joint-literal test does not reach the three-form cache. A cache attached in
`considerPlannedMetaBlockCommands` must be verified with a test that drives
the planned policy, not the ratio candidate path.

A fixed-plus-adaptive split cache was implemented (292-line diff, kept in
`/tmp/vort-br-adaptive-split-cache-20261208.diff`). It compiles and the
focused suite passes, but the joint-literal test's path never reaches it, so
the cache hit and the wire identity remain unverified. The production change
was reverted.

## Recent-distance contract

A fresh fixed-plus-adaptive implementation (257-line diff in
`/tmp/vort-br-split-cache-fresh-20261208.diff`) compiled and passed the
focused suite, but neither the q8 prepared-distance test nor the joint-literal
test hit the planned-writer cache. The remaining likely blocker is
`supportedForPlannedWriter`'s `use_recent_distances` requirement: the
`Prepared` cache is tied to the recent-distance encoding path, and the q8
planned policy does not necessarily enable recent distances. A cache for the
non-recent path needs a separate key and encoder contract; the current
`Prepared` cannot be reused as-is.

The production change was reverted; the clean tree passes the q8
prepared-distance test 36/36.

## Verified writer state, 2026-12-08

A source inspection of the current tree corrects two points in the earlier
hypothesis:

- The q8 quality schedule enables `use_recent_distances` (q >= 3) and
  `adaptive_literal` (q >= 8), so `PlannedMetaBlockPolicy.fromSchedule`
  produces both the enhanced and adaptive-literal forms. The recent-distance
  gate is not the only reason the q8 test misses.
- The physical writer already publishes an unsplit `Prepared` on a miss:
  `encodeCommandPlanWithOptionsWriteInternal` fills the cached command and
  distance frequencies, alphabets, lengths, encoders and command symbols and
  sets `cached.ready` (`src/br.zig:15199`). Only the split-frequency part is
  unpublished.
- The physical writer's emission pass recomputes `last_distances` and assigns
  `options.final_wire_state` at the end (`src/br.zig:15458`). A cache hit
  skips the counting pass, not the emission walk, so the final state does not
  need to be stored in `Prepared`; `supportedForPlannedWriter` can allow
  `final_wire_state` without adding cache state.

The earlier 257-line candidate added `supportedForPlannedWriter`, fixed and
adaptive split tables, the key identity and the publish/copy blocks, but its
test counter stayed zero. The next step is to instrument the first-form
publish and the second-form cache selection (`supportedForPlannedWriter`, key
match, split pointer presence, and whether the adaptive-literal form is
encoded at all) before adding more cache structure. The non-hit must be
localized first; wire identity alone cannot distinguish a rejected cache from
a form that never ran.

This supersedes the likely-blocker wording above.

## Wrong test surface

The q8 prepared-distance test drives the one-shot quality path:
`encodePlannedStreamWithOptionsAlloc` -> `encodeLazyCommandPlanAllocRecorded`
-> `encodePreferredCommandPlanAllocRecorded` -> the context candidate group.
That path already shares command/distance preparation through the existing
`Prepared` cache; `command_candidate_group_tests.zig` asserts that captures
are replaced by literal-model borrows while the public wire is unchanged. The
planned-writer cache added by the 257-line candidate is reached from
`considerPlannedMetaBlockCommands`, which is the incremental planned encoder
path (`src/br/incremental/planned_encoder_tests.zig` q8/q9 rows), not the
one-shot q8 test. Asserting the planned-cache counter in the one-shot test
therefore could not pass even if the planned cache worked.

The next validation must drive `IncrementalPlannedStreamEncoder` at q8/q9
with a fixed `block_len`, assert the first-form publish and second-form hit
counters, and compare the complete wire against the current encoder. The
stored 257-line diff also needs a fresh `TestOptions`/key update; do not
reapply it as-is.

## Form-count probe and rejection, 2026-12-08

Test-only counters in `considerPlannedMetaBlockCommands` were driven from
`src/br/incremental/planned_encoder_tests.zig` with 32 KiB text and binary
inputs at q8/q10/q11. Counts for each 32 KiB block set:

| Input | Quality | Calls | Enhanced | Adaptive | Joint | Recent | Fixed splits | Adaptive splits |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| text | q8 | 3 | 3 | 0 | 0 | 3 | 0 | 1 |
| text | q10 | 3 | 3 | 0 | 0 | 3 | 0 | 0 |
| text | q11 | 6 | 6 | 0 | 0 | 6 | 0 | 0 |
| binary | q8 | 3 | 0 | 0 | 0 | 3 | 0 | 3 |
| binary | q10 | 5 | 0 | 0 | 0 | 5 | 0 | 5 |
| binary | q11 | 10 | 0 | 0 | 0 | 10 | 0 | 10 |

The planned writer never runs more than one form on these inputs. Text runs
the enhanced form; binary makes every planned form return
`InvalidBlockPlan`, so the encoder falls back. There is no second form to
share command/distance preparation with, and the split-frequency cache has
no q8/q9 (or q10/q11) opportunity in this path. The one-shot q8 path already
shares through the context candidate group.

This rejects the split-frequency cache as a planned-writer optimization. The
next Brotli q8 speed work must target the matcher, distance chooser and
context physical encode identified by the q8 profile
(`br/q8-perf-profile-20261103.md`: `findBestHashMatchWithLayout` 46.24% of
process, lazy parse 20.36%, context group 9.72%, distance chooser 5.67%).
The probe and its test remain as reproducible evidence; they assert only that
the planned path is reached, not that a second form exists.

## Split-frequency cache design

The writer carries two split shapes: a fixed three/two-region
`command_block_split.Result` / `distance_block_split.Result` (six regions
maximum) and an adaptive `block_split_plan.Plan` with a dynamic type count.
The first increment should cache the fixed-result frequencies only; adaptive
plans need a heap-sized table and are a follow-up.

- Extend `Prepared` with an optional heap `SplitFrequencies`:
  command `[6][704]u32`, distance `[6][79]u32`, and the two type counts. The
  `Prepared` struct keeps its current size; the split tables are allocated
  only when the planned options carry fixed splits.
- Extend `Key` with the split identity: the types/lengths slice pointers and
  lengths and the type counts for command and distance. The three forms share
  the same `Result`, so pointer/length identity is sufficient; adaptive plan
  pointers are a separate key extension.
- On a cache miss, the writer counts into its existing stack arrays, publishes
  them into `SplitFrequencies`, and builds the alphabets, lengths and encoders
  as today. On a hit, the writer copies the split frequencies, skips the
  command/distance counting, and rebuilds the tables from the frequencies.
- Allocate the `SplitFrequencies` per meta-block in
  `considerPlannedMetaBlockCommands` through the encoder allocator and free it
  after the forms; do not grow the existing stack `Prepared` used by the
  context candidate group.

## Proposed refactor

1. Split the writer's counting pass into a command/distance part and a
   literal part. The command/distance part may be served by `Prepared`; the
   literal part still runs for every form with its split/plan.
2. Add the final wire state to the cache and let a hit assign it, so the
   planned writer can use the cache without re-walking the command stream.
3. Relax `supported` to allow the literal options while keeping the key
   unchanged, and make the `common_ready` path run the literal block/context
   frequency collection for the active form.
4. Keep the prepared cache scoped to the ordinary 79-capacity writer and to
   a single immutable command group, as today. Command/distance splits are a
   follow-up unless their per-block frequencies are cached in the same pass.

## Acceptance

- The three forms must produce byte-identical wires to the current encoder on
  the frozen 36-row level ladder.
- q8 and q9 time must improve by at least 3% over the frozen rows, with q10
  and q11 no slower and no compressed-size change.
- The full Brotli suite and the level-ladder contract must pass.

No production change accompanies this note.
