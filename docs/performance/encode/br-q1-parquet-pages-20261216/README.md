# Brotli q1 encoder screen on Parquet-like pages, 2026-12-16

Diagnostic only: production encode paths are unchanged. This note records
where `PlannedStreamEncoder.encodeWithOptionsAlloc(..., .{ .quality = 1 })`
spends time on the page payloads a Parquet writer feeds it.

## Fixture

The same page mix as `zstd-fast-parquet-pages-20261216`: 61,680 B of Int32
values (`i % 10_000`, little-endian) and 137,130 B of `u32`-length-prefixed
names from an eight-name palette, encoded with one reusable
`PlannedStreamEncoder` per iteration (128 iterations, ReleaseFast, macOS
arm64):

```
brotli q1: 456 MB/s, out/iter 23300
```

The Boltha Brotli row benchmark measures 20.6M-22.1M rows/s write
(`0.65x-0.67x` arrow-rs 31.6M-33.4M in the same interleaved pairs) at
32,754 versus 34,470 file bytes, so this encoder is the remaining write gap.

## Profile

`sample <pid> 1 1` over a 2048-iteration run (4,462 ticks; optimized binary,
inlined frames, statistical only). Self time above two percent:

- 11.7% `br.PlannedStreamEncoder.encodeWithOptionsAlloc`
- 11.7% `br.PlannedStreamEncoder.encodeChunksWithOptionsAlloc`
- 11.6% `br.writeRegularPlannedStreamMetaBlock`
- 9.8% `br.PlannedStreamEncoder.encodeChunksScratchWithOptions`
- 9.3% `br.considerPlannedMetaBlockCommands`
- 4.6% `br.considerRegularMetaBlockCommands`
- 4.0% `br.encodePlannedMetaBlockCandidate`
- 3.7% `br.encodeCommandPlanWithStandardWrite`
- 2.2% `br.considerPlannedMetaBlockPolicy`
- 32 ticks `_platform_memmove`, 13 `__bzero`

No matcher/hash/probe frames appear: unlike the Zstd and Snappy fast paths,
q1 is planner and emitter bound, not match-finder bound. Two structural notes
from reading the path: `quality != null` routes `encodeScratchWithOptions`
through the one-shot `encodePlannedStreamWithOptionsAlloc` and then copies
the result into the retained output, and `encodeChunksWithOptionsAlloc`
duplicates it again for the caller. Both copies are small (about 12 KiB per
page) but mean the retained `PlannedStreamEncoder` state is not used on the
q1 path.

## Adopted: vectorized fragment match extension

The q0/q1 fragment parser's `matchLength` extended matches one byte at a
time. It now compares sixteen-byte vectors (`@Vector(16, u8)` with a
differing-byte mask) and keeps the byte loop only for the remainder. Match
lengths and the command plan are unchanged, so the Brotli wire is unchanged
(the Parquet Brotli file keeps SHA-256 `865e3326...` and 32,754 bytes).
Interleaved A/B pairs: encoder microbench 436-455 MB/s -> 492-495 MB/s
(+8.6%...+13.4%, every optimized run faster); Boltha row write
21.45M-22.85M -> 21.72M-23.58M rows/s (seven of eight pairs faster, one
-3.0% host-noise pair).

## Adopted: four-lane q1 literal histogram

The q1 two-pass candidate's histogram collector counted literals with one
byte-at-a-time loop; the ids page's 40 KiB literal run alone cost about
52 us at that lane count. The collector now keeps four independent 1 KiB
lanes and folds them into the exact histogram in `collect`. Sums are
identical, so the candidate comparison and emitted bytes are unchanged
(same fixture SHA-256). Interleaved A/B pairs: encoder microbench
477-481 MB/s -> 516-521 MB/s (+7.3%...+9.2%, every optimized run faster);
Boltha row write 20.87M-21.63M -> 21.00M-22.84M rows/s (+0.4%...+7.7%, every
optimized run faster). `test-br` scoped filters pass 25/25 and 128/128.

## Adopted: packed literal code tables

The q0 one-pass and q1 two-pass payload writers looked up each literal's code
and width from two separate tables. Both writers now keep a local
`codes | bits << 16` table built once per candidate, so the literal loop pays
one load per symbol. Values are identical, so emitted bytes are unchanged
(same fixture SHA-256). Interleaved A/B pairs: encoder microbench
547-552 MB/s -> 567-571 MB/s (+3.4%...+3.7%, every optimized run faster);
Boltha row write 24.00M-25.32M -> 24.36M-26.49M rows/s (+1.5%...+7.6%, every
optimized run faster). Scoped `test-br` filters pass 128/128 and 55/55.

## Phase split of the q1 two-pass candidate

The q1 path builds `encodeQ1TwoPassMetaBlockCandidate` and then also runs the
general writer candidates, keeping the smaller wire. A temporary phase timer
on the fixture (512 iterations, four 64 KiB meta-blocks per iteration,
377 us/iteration total) measured per call: histogram collect 4.4 us, tree
lengths and header 4.4 us, payload emission 25.4 us — 137 us/iteration, or
36% of Brotli encode, and the two-pass wire loses to the general writer on
this data. Emission dominates, and the walk's per-symbol table lookups are
most of it, so the next structural step is an exact size-only estimator for
the two-pass candidate: count code and extra bits without writing the wire,
compare against the general candidate, and emit the two-pass wire only when
it wins. That changes no emitted bytes if the estimator is exact, but it is
a gated project (complete-wire goldens plus decoder checks) rather than a
local edit. Implementation constraints found while scoping it:
`retainSmallerMetaBlockCandidate` compares `bit_count`, not wire bytes, and
replaces only on a strict decrease, so a tie keeps the earlier candidate
(the two-pass writer runs before the general writer today). A deferred
two-pass emission must therefore compare with `<=` against the final best
and must run after the base64-split candidate in
`considerPlannedMetaBlockCommands`, because that candidate is considered
after `considerRegularMetaBlockCommands` and currently loses ties to the
two-pass writer. The counting visitor must mirror the payload writer's bit
accounting exactly (command/distance/literal code widths plus extra bits)
and fail with `InvalidBlockPlan` for the same inactive-symbol cases.

Next: a planner/emitter deep dive (command planning, entropy model reuse,
candidate arbitration) rather than a matcher screen. The screen exists so
the next session does not repeat it.
