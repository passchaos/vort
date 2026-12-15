# Zstd fast encoder screen on Parquet-like pages, 2026-12-16

Diagnostic only: production encode paths are unchanged. This note records
where `FrameOptions{ .strategy = .fast, .fast_acceleration = 2 }` spends time
on the page payloads a Parquet writer feeds it, so a future encode project
does not repeat the measurement.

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
