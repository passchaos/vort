# Mega translation unit split plan, 2026-12-02

Status: plan with Stage 1 steps 1-3 landed (`19f611d2`, `84de6d1a`,
`a140d328`); `br.zig` is down from 46,664 to 37,024 lines with no production
code moved. The architecture rules cap
facades at 2,000 lines, production modules at 1,500, and require an explicit
split plan for any file above 3,000. Three codec facades exceed that by an
order of magnitude, and every edit inside them pays a whole-library
ReleaseSafe compile of two to three hours before a gate can run.

| File | Lines | Inline test lines | Test blocks | Production lines |
| --- | ---: | ---: | ---: | ---: |
| `src/zstd.zig` | 50,218 | not yet measured | not yet measured | — |
| `src/br.zig` | 46,664 → 37,024 | ~17,030 | 462 | ~29,634 |
| `src/deflate.zig` | 23,936 | not yet measured | not yet measured | — |
| `src/root.zig` | 12,630 | not yet measured | not yet measured | — |
| `src/lz4.zig` | 10,736 | not yet measured | not yet measured | — |

`br.zig` already imports 118 distinct submodules under `br/encoder/`, so the
extraction pattern is established; the facade has simply kept its tests and
its glue. The plan below is written against `br.zig` because it was measured;
the same order applies to the others once their test share is known.

## Stage 1: move inline tests out (no production change)

Tests are 36% of `br.zig` and reference the facade through a small test
codec struct that exposes only what the test needs. The pattern already
exists: `DeferredPreferredTestCodec` in `br.zig` wraps private counters and
entry points as `pub` members, and `br/encoder/deferred_preferred_tests.zig`
takes it as `comptime C`. Each moved block leaves a one-line hook:

```zig
test "Brotli metadata quota contracts" {
    try @import("br/encoder/metadata_quota_tests.zig").run(@This());
}
```

The measured shape after two steps: of 462 blocks, 49 use `@This()`, 80 a
relative `@import`, 9 a relative `@embedFile`, and 268 touch a private item.
Those 406 stay in place until a test-support struct or a path fix exists for
them. The remaining 105 public-only blocks are out.

1. **Landed.** The 27 contiguous static dictionary upstream-window blocks
   (5,095 lines) into `br/static_dictionary_upstream_tests.zig`, one
   function per test through the importing module's helper.
2. **Landed.** The 105 public-only blocks (2,835 lines) into
   `br/public_api_tests.zig`, every public reference qualified through
   `br.`, discovered by the existing test import block.
3. **Landed.** A pub `BrTestSupport` struct re-exports the 25 private names
   the moved tests reference most; 29 blocks whose private references all
   live in that set (1,878 lines) move into `br/encoder_contract_tests.zig`
   through `S.`. A member cannot re-export its own name, so each outer name
   is aliased `support_<name>` first.
4. The 49 `@This()` hook blocks need no move; they are already one line
   each. The 80 relative-`@import` blocks are mostly hooks too.
5. The remaining 239 private-touching blocks (6,788 lines) reference a
   long tail, and growing the support struct is not the way through them. A
   greedy pass that adds the name unlocking the most lines each round, over
   sixteen rounds, unlocks only 10 blocks and 305 lines while 229 blocks
   remain: `inline_distance_tree_count`, `prepareDistanceLookup`,
   `commandEntryForLengths` and `readPrefixCode` each unlock nothing on
   their own because every block that uses them also uses three or four
   other private names. Covering most of the tail would need a support
   surface of a hundred or more members, which would expose the facade's
   internals more widely than leaving the tests in place. Those blocks stay
   in the facade until Stage 2 moves the production group they exercise;
   a test that moves with its subject needs no support member at all.
6. The 9 `@embedFile` blocks move last, with their paths rewritten relative
   to the new file and a check that the embedded payload is still the
   intended one.

A block that reads a private item gets that item exposed through the
relevant test codec, never by making the production item `pub`. Every stage
ends with the focused Native/WASI gates for the moved tests and the full
Brotli regression at the same test count (1,754 passed, one skipped), so a
move cannot silently drop a test.

Expected result: `br.zig` near 29,600 lines, all production code untouched.

## Stage 2: extract the encoder write path by dataflow boundary

The production half separates along the architecture's named stages. Each
extraction moves one cohesive group into `br/encoder/` behind a strategy
struct, following `context_candidate_group.zig` and
`command_group_selection.zig`, which already take the facade as `comptime S`.

A sizing pass on the first target sets expectations. The split candidate
cascade is nine functions and about 591 lines, and it references 56
top-level declarations in the facade: 3 public and **53 private**. The
private set is the encoder write path
(`encodeCommandPlanWithOptionsAllocRecorded`, the six
`encodeEntropy*WireCandidateAllocRecorded` emitters,
`freeQualityRecorded`), the split planners (`chooseAdaptiveLiteralSplitAlloc`,
`chooseCommandAndDistanceSplitsAlloc`, `SplitPlanOwner`), the prepared
modules and their strategies, the option and shape types
(`CommandPlanEncodeOptions`, `LazyWireOptions`, `PreferredShape`), a dozen
imported modules, and twelve test counters. Every one becomes a strategy
member. The counters should move with the cascade and be read back by the
test codec, rather than exposing mutable globals through the strategy.

That is the smallest cohesive boundary, so every later Stage 2 group is at
least this coupled. Plan one group per session, with the qualification
scripted as the test moves were, and expect a 25-minute Brotli compile per
iteration. The order stays:

1. **Split candidate cascade** (~591 lines, 53-member strategy):
   `encodeEntropySplitCandidateWithReferenceRecorded`,
   `splitCandidatePrimaryOptions`, `encodeEntropyAdaptiveDistanceSplitCountedRecorded`,
   `encodeCountedAdaptiveDistanceContextsRecorded`,
   `encodeCountedAdaptiveLiteralCandidateRecorded`, `countedAdaptiveLiteralUnsupportedReason`,
   `useCountedAdaptiveDistanceContexts`, the per-site test counters and the
   `considerCounted` helper into `br/encoder/split_candidate_cascade.zig`.
   This is the one the winner-only emission work keeps touching.
2. **Command plan writer** (~1,300 lines): `encodeCommandPlanWithOptionsWriteInternal`
   and its header/payload helpers into `br/encoder/command_plan_writer.zig`,
   with the counting-writer and physical-writer variants as `comptime`
   strategies over one body.
3. **Preferred command plan** (~300 lines): `encodePreferredCommandPlanRecordedImpl`,
   `finishDeferredPreferredGroupRecorded`, `emitDeferredPreferredFrameRecorded`
   and `PreferredFrameView` into `br/encoder/preferred_command_plan.zig`.
4. **Quality schedule and public planned entry** (~1,200 lines):
   `encodePlannedStreamQualityWithOptionsAllocRecorded`,
   `encodePlannedStreamWithScratchAlloc`,
   `encodePlannedStreamWithPreparedSharedDictionaryAlloc` and the
   `resolvedQualitySchedule` / `qualityWireOptions` glue into
   `br/encoder/planned_stream.zig`.
5. **Large-window decoder payload skip** (~2,800 lines):
   `skipDecodedCompressedPayloadLargeWindow` and
   `readSingleSymbolPrefixForIncremental` into `br/decode/large_window_skip.zig`.

Each extraction keeps the public API in `br.zig` as a thin re-export, so
callers and the CLI do not change. The facade's `pub const X = @import(...)`
aliases are the only edits outside the moved group.

## Stage 3: the other facades

Measure the test share of `zstd.zig`, `deflate.zig`, `root.zig` and
`lz4.zig` with the same awk, apply Stage 1 to each, then repeat Stage 2 per
codec along the roadmap's boundaries: Zstd policy separation and
`BlockPlan`, Deflate reusable matcher/workspace and direct wrapper sinks.

## Gates

Every commit runs `zig fmt --check`, `git diff --check`, the focused
Native/WASI gates for the touched subsystem, and the full codec regression
at an unchanged test count. A move that changes any wire, any test count or
any public declaration is rejected. The whole-library `test check check-wasm`
gate runs once at the end of each stage, not per commit, because it costs
two to three hours and the per-codec regressions already cover the moved
code.
