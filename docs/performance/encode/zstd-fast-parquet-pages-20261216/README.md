# Zstd fast encoder screen on Parquet-like pages, 2026-12-16

This note records where `FrameOptions{ .strategy = .fast, .fast_acceleration
= 2 }` spends time on the page payloads a Parquet writer feeds it, and the
first optimization adopted from that screen: the exact literal-fallback lower
bound that skips a discarded fallback plan (see below).

## Fixture

Boltha's 16,384-row `id:Int32?`, `name:Utf8?` PLAIN Data Page V2 batch has two
page bodies: 61,680 B of Int32 values (`i % 10_000`, little-endian) and
137,130 B of `u32`-length-prefixed names drawn from an eight-name palette.
A standalone Zig program builds those two buffers and calls
`vort.zstd.encodeFrameWithOptionsAlloc` with the production options above.

```
encode 50895360 bytes in 112292208 ns => 453 MB/s (ids 61680B names 137130B)
```

256 iterations, ReleaseFast, smp_allocator, macOS arm64. The same options
through Boltha's Parquet row writer measure 25.1-25.5M rows/s (README), and
the libzstd-backed arrow-rs writer measures 42.5-49.0M rows/s on the same
batch, so the fast encoder is the dominant remaining write gap.

## Profile

`sample <pid> 2 1` over a 4096-iteration run (1,420 ticks on the encode
thread; optimized binary, inlined frames, statistical only):

- 728 `encodeNativeFrameWithOptionsAlloc`
  - 630 `controlled_frame.writeBlockImpl`
    - 442 `writePreparedRecordBlockTo` (+116/+48/+16 inlined siblings)
      - 430 `emitBestSequenceCompressedBlockWithScratch`
        - 318 `emitSequenceLiteralsSection` (candidate literal emission)
          - 178 `emitHuffmanLiteralsSectionWithPlan` (`emitLongHuffmanStream`)
        - 86 `emitSequenceLiteralsSection` (other callsite:
          `smallHuffmanLiteralPlan` table build)
    - ~150 `controlled_fast.planSingle` (match planner, `probeReps` inside)
  - 46 `_platform_memmove`, 14 mmap/munmap, 20 `NativeFrameEncoder.deinit`

So on this shape the literal Huffman path (per-block table build plus
bitstream emission) is about half of encode time, the fast match planner
about a fifth, and frame setup/teardown a few percent. `emitLongHuffmanStream`
is already a four-symbol unrolled 32-bit accumulator loop with
`ensureUnusedCapacity`, so emission has little obvious headroom; the
per-block table build on the sequence-candidate path has no repeat-table
reuse in this flow (`previous_huffman_plan` only feeds the fallback plan),
which is the first hypothesis worth a bounded screen. Changing entropy
decisions changes emitted bytes, so any candidate needs the full
complete-wire and decoder-contract gates.

## Adopted: exact fallback lower bound

`writePreparedRecordBlockTo` used to prepare the complete literal-only
fallback plan (whole-block Huffman frequencies, tree, FSE search and stream
sizes) before comparing it with the sequence candidate. On this fixture that
plan was 29% of encode time and was discarded whenever the candidate won,
which is every block of both pages.

For a non-RLE block the fallback wire is at least its 3-byte block header, a
3-byte literals header, one bit per literal byte across the entropy streams,
and the trailing sequence-count byte; a raw fallback is `3 + block.len`.
When the sequence candidate already fits under `min(3 + block.len, 7 +
ceil((block.len + 1) / 8))`, the exact size comparison must pick it, so
preparing the fallback only produces a discarded plan. RLE blocks keep the
old path because their raw fallback is a 4-byte RLE block.

The candidate and state updates are identical on that branch, so emitted
bytes are unchanged: both fixture frames keep byte-identical sizes and
SHA-256 hashes (`ids` 23,106 B, `names` 97 B) before and after. Interleaved
A/B pairs:

- encoder microbench, three pairs: 462-464 MB/s -> 554-558 MB/s
  (+19.7%...+20.1%), identical 23,203 B per iteration.
- Boltha Parquet zstd row write, three pairs: 26.27M-26.68M rows/s ->
  29.41M-29.99M rows/s (+11.9%...+13.4%), identical 29,348 B files.

Every optimized run beat every baseline run. Scoped ReleaseSafe encoder
contracts (`Zstd external sequence encoding contracts`, `Zstd Huffman
fallback`, `Zstd encode controls`) pass 48/48, and parquet-rs reads the
optimized writer's zstd file.

## Adopted: vectorized match extension

`controlled_source.Source.match` extended matches one byte at a time. On the
names page the parser finds a single match that covers the whole 128 KiB
block, so that loop alone ran ~131k iterations; the ids page repeats every
40 KiB. The extension now compares 16-byte vectors (`@Vector(16, u8)`,
XOR plus `@ctz` of the differing mask) when both sides live in the current
block, and eight-byte words through the virtual dictionary|history|block
stream otherwise, keeping the byte loop only for the segment-boundary tail
and the final `< 16`/`< 8` remainder. Match lengths and offsets are
computed identically, so emitted bytes are unchanged (same fixture SHA-256:
`ids` 23,106 B, `names` 97 B).

Interleaved A/B pairs on top of the fallback bound:

- encoder microbench, three pairs: 505-509 MB/s -> 563-567 MB/s
  (+10.7%...+12.3%), identical 23,203 B per iteration.
- Boltha Parquet zstd row write, three pairs: 26.77M-27.54M rows/s ->
  28.14M-29.39M rows/s (+3.0%...+7.5%), identical 29,348 B files.

Against the pre-optimization baseline the encoder moves from 462-464 MB/s to
563-567 MB/s (+21.6%...+22.4%). Scoped ReleaseSafe encoder contracts pass
48/48.

## Adopted: wide-store Huffman stream flush

The four-symbol literal loop flushed with an optional u32 store plus a
byte-at-a-time `while (bit_count >= 8)` loop. It now keeps `bit_count < 8` at
the top of each group, stores a whole u64 of the accumulator unconditionally,
advances the output cursor by `bit_count / 8`, and keeps the remaining
`bit_count & 7` bits. The reservation grows by eight slack bytes; the
unearned high bytes are overwritten by the next store or the tail. Emitted
bytes are unchanged (same fixture SHA-256).

Interleaved A/B pairs against the vectorized-match build:

- encoder microbench, three pairs: 602-612 MB/s -> 713-733 MB/s
  (+18.4%...+19.7%), identical 23,203 B per iteration.
- Boltha Parquet zstd row write, three pairs: 25.49M-28.08M rows/s ->
  26.98M-30.59M rows/s (+4.0%...+19.7%), identical 29,348 B files.

Against the pre-optimization baseline (462-464 MB/s) the encoder is now
713-733 MB/s (+54%...+58%). Scoped ReleaseSafe encoder contracts pass 48/48.

## Adopted: eight frequency counter lanes

The whole-block and literal Huffman plans count symbol frequencies through
`addBytesToSmallHuffmanFrequencies`. Four independent lanes left a
read-modify-write chain on full-alphabet literals; eight lanes halve the
count on the Parquet page mix (isolated 40 KiB count: 19.5 us -> 10.3 us,
in-process, same binary). Sums are identical, so emitted bytes are unchanged
(same fixture SHA-256). Each encode iteration counts twice (candidate
literals and the ids block's fallback), so the row-level effect is about 2-5%
and host noise dominates single pairs: six of eight interleaved row pairs
measured 1.2%-10.7% faster, two measured 5.2% and 6.1% slower, mean +2.5%.
The isolated counter and plan measurements are unambiguous; the row result is
recorded as measured.

## Rejected: fused dual hash loads

Reading one u64 per position and deriving both the short and long hash keys
(history seeding, block inserts, and the planDouble short/long lookup) was
byte-identical but measured 692/714/727 MB/s against 717/724/720 MB/s for the
unfused build in three interleaved pairs: one pair faster, two slower. The
compiler already merges the two adjacent loads, and the extra remainder branch
cost more than it saved, so the fusion was reverted.

## Adopted: bulk history seeding

`seedRangeHistory` now runs positions whose full history word is available
through a tight loop that skips the per-position bounds branch, falling back
to `insertHistory` only for the last few positions. Byte-identical (same
fixture SHA-256). Encoder microbench, three pairs: 713-730 MB/s -> 725-735
MB/s (+0.7%...+1.7%), every optimized run faster; the row-level effect is
within host noise, so the change is recorded here rather than in the Boltha
benchmark.

## Adopted: halved fast-parser seed density

The fast parser reseeded the whole dictionary/history window at the parse
acceleration step before every block. Halving that density
(`seed_stride_scale = 2`) keeps the same candidate rules but stores half the
seed positions. Ratio screens on five 200 KB corpora (JSON text, random,
repeated phrase, source-like text, structured records) measure 15181->15167,
200015->200015, 88->89, 124->124, and 67657->67581 bytes, so the density cut
is ratio-neutral to slightly smaller; the Parquet zstd row file stays 29,348
bytes. Interleaved row pairs: 34.36M-35.92M -> 37.50M-39.45M rows/s
(+6.3%...+14.8%, every pair faster), and the encoder microbench measures
826 -> 976 MB/s on the same pages. One archived-wire fixture
(`dictionary_incremental_exact`) encoded different sequence bits at the same
length and was regenerated; the complete zstd suite passes 1611/1611,
`check-wasm` compiles 226/226 steps, the Boltha Debug suite passes 1728/1728,
and the arrow-rs interop matrix decodes the new frames in both directions.

## Adopted: packed literal lookup in the Huffman emitter

`emitLongHuffmanStream` (16% of encode self time) read two tables per literal:
`codes[256]usize` and `bit_counts[256]u8`. Both now live in one
`entries[256]u32` table (`code | bits << 16`; literal codes are capped at 11
bits), halving the table loads and the footprint from 2.25 KiB to 1 KiB.
Codes and widths are unchanged, so the emitted frames are identical
(microbench output 23,203 B/iteration). Interleaved long-run pairs
(40,960 iterations each): 810-843 MB/s -> 834-854 MB/s, six of seven pairs
faster by +1.3%...+5.4% (mean about +2.4%) with one -0.4% pair inside the
host's run-to-run spread; the row-level zstd benchmark is too noisy at
16 iterations to resolve the change. The scoped zstd suites pass 48/48,
`check-wasm` compiles 226/226 steps, and the Boltha Debug suite (1728/1728)
and interop matrix stay green.

Screened and rejected on the same fixture: giving the fast parser's hash
tables an LZ4-style occupancy bitset (kilobytes cleared per block instead of
the full 128 KiB tables) lost every pair (822-821 MB/s base versus
798-818 MB/s candidate) because the per-insert bitset read-modify-write
costs more than the streaming clear it replaces. A single reusable
`LevelFrameEncoder` across calls was 6% slower than the one-shot API
(806-808 MB/s versus 857 MB/s) because its reusable output path copies the
selected frame; fusing the fast seed loop's two hash loads into one
eight-byte read was inside noise (the seed loop is store-bound); fusing the
literal gather with the eight-lane frequency count lost every pair (the
separate pass runs from a hot L1 buffer).

## Related: Snappy match extension on the same pages

vort's Snappy `countMatch` also extended matches one byte at a time, and the
names page's long repeated runs walk most of the block. The extension now
compares sixteen-byte vectors (`@Vector(16, u8)` plus a differing-byte mask)
and keeps the byte loop only for the final remainder. Match lengths are
identical, so the compressed block is unchanged (the Parquet Snappy file
keeps SHA-256 `0e72d2ec...` and 55,063 bytes). Interleaved A/B pairs on the
Boltha Snappy row write: 52.63M-55.00M -> 57.79M-63.48M rows/s
(+9.8%...+15.4%), every optimized run faster. The raw block encoder also
reserved Snappy's official worst-case bound (32 + n + n/6) once instead of
growing the output list through the emit loops; long-run A/B pairs
(163,840 iterations) measure 720-826 MB/s -> 784-862 MB/s (+4.4%...+10.2%,
every pair faster) with identical block bytes. A reusable `snappy.Encoder`
was screened and rejected: keeping the hash table across calls was 3-4%
slower than the one-shot API on this fixture, so the per-call table stays.
`zig test src/snappy.zig` passes 76/76.

## Reproduction

Build the microbench against this checkout:

```
zig build-exe -O ReleaseFast --dep vort -Mroot=zstd_fast_profile.zig \
  -Mvort=src/root.zig -femit-bin=/tmp/zstd_fast_profile
/tmp/zstd_fast_profile
```

The fixture builder is 20 lines: fill a `[]u8` with `writeInt(u32, ...)`
values and append `len ++ name` pairs; both buffers are passed to
`encodeFrameWithOptionsAlloc` in a loop. No Vort source changed in this
screen.
