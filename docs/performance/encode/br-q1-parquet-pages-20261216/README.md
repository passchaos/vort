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

## Adopted: q1 two-pass size estimator

The q1 two-pass candidate cost 36% of Brotli encode (see the phase split
below) and lost to the general writer on every input, so its wire is now
measured instead of emitted. `Q1TwoPassPlan` factors the shared histogram,
alphabet, tree-length, and encoder setup out of
`encodeQ1TwoPassMetaBlockCandidate`; `measureQ1TwoPassMetaBlockCandidate`
writes the header into the scratch wire to count its bits, then walks the
command plan with `Q1TwoPassSizeVisitor`, which mirrors the payload writer's
accounting exactly (command/distance/literal code widths plus extra bits)
and fails with `InvalidBlockPlan` on the same inactive-symbol cases.
`considerRegularMetaBlockCommands` returns the measured bit count;
`considerPlannedMetaBlockCommands` emits the two-pass wire only when
`bits <= best.bit_count` after the base64-split candidate, so ties keep the
two-pass wire exactly as before and the emitted bytes are unchanged (the
Parquet Brotli fixture keeps SHA-256 `865e3326...` and 32,754 bytes).
Interleaved A/B pairs: encoder microbench 551-557 MB/s -> 693-699 MB/s
(+24.4%...+26.6%, every optimized run faster), output identical at
23,300 B/iteration. On the Boltha 16,384-row `id:Int32?`, `name:Utf8?` row
fixture the write measured 30.28M-30.85M rows/s at the same 32,754-byte
files (three interleaved pairs against arrow-rs 28.99M-33.89M, `0.90x`-`1.06x`
under shared host load; the low arrow-rs pair is load noise). `test-br`
scoped filters pass 128/128, 55/55, and 25/25; the Boltha Debug suite passes
1728/1728 and the dictionary/codec interop matrix stays green.

## Adopted: packed literal runs in the standard writer

After the estimator, `sample` attributed 54% of encode self time to
`encodeCommandPlanWithStandardWrite`; a temporary phase timer inside it split
the standard writer into histogram 10 us, trees+header 1 us, encoder setup
1 us, and payload 26 us per 64 KiB call. A temporary command census showed
the fixture's insert runs average about 1,430 literals (about 7 commands per
49 KiB block), so the plain literal path now packs each run through a 32-bit
reservoir (`writePackedLiteralRun`) and stores whole words, instead of
calling `writeHuffmanBits`' capacity-checked byte loop once per literal.
Only the plain path is batched; split/context trees and generic (counting)
writers keep the per-literal calls. Output bytes and bit positions are
unchanged (the Parquet Brotli fixture keeps SHA-256 `865e3326...` and
32,754 bytes). Interleaved A/B pairs: encoder microbench 685-702 MB/s ->
1085-1099 MB/s (+54.6%...+60.4%, every optimized run faster), output
identical at 23,300 B/iteration. Interleaved old/new Boltha row binaries:
29.16M-30.64M -> 35.16M-36.99M rows/s (+18.5%...+24.5%, every optimized run
faster, identical 32,754-byte files). Scoped `test-br` filters pass 128/128,
55/55, and 25/25; the Boltha Debug suite passes 1728/1728 and the interop
matrix stays green.

Rejected with evidence: packing the standard writer's literal code tables
into a `codes | bits << 16` array (the q0/q1 trick) made the encoder slower
here, 720-725 MB/s -> 684-686 MB/s in every interleaved pair; the extra
256-entry table build and unpacking cost outweighed the saved load once the
per-literal call overhead was already small. Counting the standard writer's
literals into a zeroed dense histogram (instead of the sparse seen-bitmap
collector) also lost every interleaved pair, 1123-1175 MB/s -> 1071-1140
MB/s; the plain counter increment did not beat the bitmap check on this
literal mix.

Measured for future work: reusing one `PlannedStreamEncoder` across many
pages removes the per-encoder allocation churn and moved the microbench
1140-1158 MB/s -> 1328-1351 MB/s (+16%...+18%, every run faster, identical
output), but a lifetime of only two pages (the Boltha row shape) showed no
gain (1124-1153 MB/s), so this needs caller-level reuse across a whole file
before it pays off.

Rejected with evidence: widening the fragment parser's match extension from
sixteen-byte to thirty-two-byte vectors lost every long-run pair,
1534-1540 MB/s -> 1481-1513 MB/s; unrolling two sixteen-byte compares per
iteration was inside noise (1490-1504 MB/s base versus 1492-1505 MB/s,
one pair each way), so the single sixteen-byte loop stays. Swapping the
candidate wire buffers in `retainSmallerMetaBlockCandidate` instead of
copying the winner violates the warmed-stream retained-capacity contract
(the incremental tests require exact capacity stability and zero allocation
on a warmed stream, and the alternating scratch buffer regrew), so the
copy stays. Fusing the zstd fast seed loop's two hash loads into one
eight-byte read was inside noise (832-836 MB/s base versus 829-833 MB/s
candidate); the seed loop is store-bound, not load-bound. Fusing the zstd
literal gather with its eight-lane frequency count also lost every pair
(815-819 MB/s -> 810-817 MB/s); the separate count pass runs from a hot L1
buffer and beats sharing the copy loop's critical path. Making the q1
literal reservoir store one word per literal instead of one per completed
thirty-two-bit group lost every pair as well (1762-1785 MB/s ->
1612-1623 MB/s): the extra store traffic outweighed the removed branch.
Fusing the fragment parser's runtime-length anchor compare into masked
eight-byte loads was inside noise (1689-1750 MB/s base versus 1687-1764
MB/s, four wins, one tie, one -0.1% pair), so the byte compare stays.

## Adopted: histogram-weighted literal bits in the measure

The two-pass size visitor added one code-width lookup per literal byte while
walking the block, even though `plan.histograms.literals` already holds the
exact per-symbol counts. The visitor's literal callback is now empty and the
literal payload bits are added once as
`sum(frequency * code_width)` over the 256-symbol histogram, with the same
inactive-symbol rejection (width zero with non-zero frequency). Command,
distance, extra-bit, and count validation accounting is unchanged, so the
measured bit count and every emitted byte are identical (the Parquet Brotli
fixture keeps SHA-256 `865e3326...` and 32,754 bytes). Interleaved long-run
pairs: 1470-1525 MB/s -> 1585-1632 MB/s (+6.2%...+10.1%, every pair faster),
output identical at 23,300 B/iteration. Interleaved old/new Boltha row
binaries: 39.24M-41.49M -> 41.99M-42.19M rows/s (five pairs, every optimized
run faster, identical 32,754-byte files; one cold first-run pair excluded
from the ratio). The measure also stopped building the three encoder code
tables (`buildQ1TwoPassPlan(false, ...)`; the size visitor reads code widths
from the tree lengths instead), which moved the long-run microbench
1645-1672 MB/s -> 1680-1708 MB/s (+2.1%...+2.5%, every pair faster, identical
output). Three final interleaved Boltha pairs against arrow-rs measure
43.12M-43.65M versus 33.67M-33.87M rows/s (`1.28x`-`1.30x`, every Boltha run
faster) at the same 32,754 versus 34,470 byte files. Scoped `test-br` filters
pass 128/128, 55/55, 65/65, and 25/25; `check-wasm` compiles 226/226 steps;
the Boltha Debug suite passes 1728/1728 and the interop matrix stays green.

## Adopted: shared literal histogram from the q1 two-pass measure

The q1 two-pass measure already collects the block's literal histogram with
the four-lane collector, and the general writer that follows recounted the
same literals with the sparse seen-bitmap loop. The measure now fills a
caller-owned `Q1TwoPassPlan`, and `considerRegularMetaBlockCommands` passes
`histograms.literals` to the general candidate as
`CommandPlanEncodeOptions.prepared_literal_histogram`. The plain literal path
memcpys the dense histogram and builds the alphabet with
`alphabetFromFrequenciesInto`, which produces exactly the
(frequency desc, symbol asc) order `sortByFrequencies` normalizes the sparse
collector to, so the emitted bytes are unchanged (the Parquet Brotli fixture
keeps SHA-256 `865e3326...` and 32,754 bytes). Split, context, prepared-cache,
and literal-model paths keep their own collection. Interleaved A/B pairs:
encoder microbench 1178-1184 MB/s -> 1349-1528 MB/s (+14.0%...+29.2%, every
optimized run faster), output identical at 23,300 B/iteration. Interleaved
old/new Boltha row binaries: 36.40M-37.74M -> 40.67M-41.68M rows/s
(+9.9%...+13.2%, five pairs, every optimized run faster, identical
32,754-byte files). Scoped `test-br` filters pass 128/128, 55/55, and 25/25;
the Boltha Debug suite passes 1728/1728; `check-wasm` compiles 226/226 steps
and the interop matrix stays green.

## Adopted: generation-stamped fragment hash table

`fast_fragment.Scratch.prepare` cleared the whole fixed-hash table with
`@memset` at every q0/q1 block start; on the fixture that is 917 KiB of
zeroing per iteration for a table the parser writes only tens of times.
Entries now carry a per-block generation stamp,
`(generation << 24) | (position + 1)`, so an entry from another generation
reads as empty and `prepare` only resizes the table. The 24-bit position
field covers the complete 16 MiB meta-block limit; the 8-bit generation
falls back to one real clear per 255 blocks, amortizing to a fraction of a
byte per input byte. Lookups and candidate selection are unchanged, so the
emitted bytes are identical (the Parquet Brotli fixture keeps SHA-256
`865e3326...` and 32,754 bytes). Short 2048-iteration pairs are within noise
(4/5 faster, one -0.2% pair), so the adoption evidence is six interleaved
long-run pairs (40,960 iterations): 1501-1532 MB/s -> 1517-1551 MB/s
(+0.1%...+3.3%, every pair faster, mean about +1.2%), identical output at
23,300 B/iteration. Scoped `test-br` filters pass 128/128, 55/55, 65/65, and
25/25; `check-wasm` compiles 226/226 steps; the Boltha Debug suite passes
1728/1728 and the interop matrix stays green.

## Adopted: reassociated fragment hash multiply

`hashAt` shifted the assembled anchor word left before multiplying by the
mix constant. Because `(value << shift) *% mul == value *% (mul << shift)`
modulo 2^64, the shifted constant is loop-invariant and the parser now pays
one multiply per position without the per-position shift; hash values, table
slots, and emitted bytes are identical (the Parquet Brotli fixture keeps
SHA-256 `865e3326...` and 32,754 bytes). Interleaved long-run pairs:
1703-1756 MB/s -> 1736-1770 MB/s (+0.4%...+2.3%, six of six pairs faster,
mean about +1.1%). Scoped `test-br` filters pass 128/128, 55/55, 25/25, and
65/65; `check-wasm` compiles 226/226 steps; the Boltha Debug suite passes
1728/1728 and the interop matrix stays green.

## Adopted: eight-lane q1 literal histogram

The q1 two-pass collector counted literals in four lanes; the zstd literal
counter had already shown eight lanes more than double the count
throughput on full-alphabet data. The collector now uses eight lanes and
folds them with identical sums, so the plan histograms and emitted bytes are
unchanged (the Parquet Brotli fixture keeps SHA-256 `865e3326...` and
32,754 bytes). Interleaved long-run pairs: 1709-1741 MB/s -> 1812-1824 MB/s
(+4.6%...+6.3%, every pair faster), output identical at 23,300
B/iteration. Scoped `test-br` filters pass 128/128, 55/55, 25/25, and 65/65;
`check-wasm` compiles 226/226 steps; the Boltha Debug suite passes 1728/1728
and the interop matrix stays green.

## Phase split of the q1 two-pass candidate

The q1 path builds `encodeQ1TwoPassMetaBlockCandidate` and then also runs the
general writer candidates, keeping the smaller wire. A temporary phase timer
on the fixture (512 iterations, four 64 KiB meta-blocks per iteration,
377 us/iteration total) measured per call: histogram collect 4.4 us, tree
lengths and header 4.4 us, payload emission 25.4 us — 137 us/iteration, or
36% of Brotli encode, and the two-pass wire loses to the general writer on
this data. Emission dominated, so the adopted estimator above keeps only the
header write plus a bit-counting walk. Constraints that made the deferred
emission byte-identical: `retainSmallerMetaBlockCandidate` compares
`bit_count`, not wire bytes, and replaces only on a strict decrease, so a tie
keeps the earlier candidate (the two-pass writer ran before the general
writer). The deferred two-pass emission therefore compares with `<=` against
the final best and runs after the base64-split candidate in
`considerPlannedMetaBlockCommands`, because that candidate is considered
after `considerRegularMetaBlockCommands` and lost ties to the two-pass writer.
The counting visitor mirrors the payload writer's bit accounting exactly
(command/distance/literal code widths plus extra bits) and fails with
`InvalidBlockPlan` for the same inactive-symbol cases.

Next: a planner/emitter deep dive (command planning, entropy model reuse,
candidate arbitration) rather than a matcher screen. The screen exists so
the next session does not repeat it.
