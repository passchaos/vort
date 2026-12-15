# LZ4 block match extension vectorization, 2026-12-16

The LZ4 fast parser extended matches one byte at a time in
`insertAndFindBest`. The Parquet page mix used by the encode screens
(61,680 B of Int32 values plus 137,130 B of length-prefixed names) contains
long repeated runs, so that loop walked most of the block.

`matchLength` now compares sixteen-byte vectors (`@Vector(16, u8)` with a
differing-byte mask) and keeps the byte loop only for the remainder. Match
lengths are identical, so the emitted block is unchanged (the Parquet
LZ4_RAW file keeps SHA-256 `d76e9285...` and 55,366 bytes).

Interleaved A/B pairs with the Boltha LZ4 preset (`chain_depth = 2`,
`acceleration = 2`):

- encoder microbench, three pairs: 1,154-1,185 MB/s -> 1,461-1,494 MB/s
  (+23.7%...+29.0%), identical 40,861 B per iteration.
- Boltha LZ4_RAW row write, three pairs: 32.59M-34.78M rows/s ->
  39.50M-40.56M rows/s (+15.8%...+24.4%), identical 55,366 B files.

`zig build test-lz4` passes 101/101.
