# Zstd 16-byte copy loops, 2026-12-09

After the per-block state fix, the next profile of the dense Zstd executor
showed the 16-byte wildcopy loops moving one vector per iteration. libzstd's
`ZSTD_wildcopy` issues two 16-byte copies per iteration once a match exceeds
one chunk, so the loop-control overhead differs on long matches and long
literal runs.

## Landed change

Commit `9d30b04` unrolls `appendForwardWildcopy16` and
`appendBulkWildcopy16` to two ordered 16-byte moves per iteration. The
`roundUp(len, 16)` writable contract and the 16-byte overrun bound are
unchanged. For overlapping matches, each load stays before the store it
feeds, so distances of 16..31 still observe the bytes written by the previous
move; a unit test over overlapping matches already covers that range.

Measured on the [216-row cold campaign](decode/zstd-copy-unroll-20261209/README.md):
Zstd 1 MiB group 1.2322 -> 1.2113 (-1.70%), 64 KiB 1.1836 -> 1.1758
(-0.66%), full 1.2202 -> 1.2061 (-1.16%). All 72 Zstd rows 1.2119 -> 1.1976
(-1.17%, throughput 82.51% -> 83.50%). Deflate and Brotli control groups stay
within 0.55%. `mozilla` 1 MiB L3 reaches 1.387 (-13.9% from the December 8
baseline, including the per-block state change).

This is below the default three-percent merge bar; it is kept because the
effect is consistent across all three Zstd groups, the mechanism is a plain
loop-control reduction, and the controls do not regress. The 216-row matrix
validates exact output on every iteration.

## Rejected: libzstd-shaped unconditional first copy

Making the first 16-byte move unconditional and then running a two-copy loop
(the literal `ZSTD_wildcopy` shape) regressed `dickens` 1 MiB L19 by 9.7%
across repeated runs while improving `nci` 64 KiB L19 by 2.6%. The callers
already route matches of at most 16 bytes to a single-move helper, so the
unconditional move mostly duplicated that branch and changed the loop layout.
The pair-only loop was kept instead.

## Rejected: 4-way unroll

A 64-byte unroll measured +1.4%..+2.9% against the 2-way version on
`dickens` 1 MiB L19 and `mozilla` 1 MiB L3. Two moves per iteration is the
local optimum.

## Next

The remaining Zstd gap on level-19 rows is the per-sequence executor itself
(Vort self time 47% versus libzstd 41% on `dickens` 1 MiB L19) with register
spills in the annotated loop. The next attempt should change the sequence
state or copy shape structurally, not add another loop variant; table
construction is now only about 2.4% of samples on those rows.
