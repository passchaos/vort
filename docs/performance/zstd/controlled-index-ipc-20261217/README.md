# Controlled index construction for complete IPC writing

Production increment: `48768f4`. Baseline: `da6695f`.
The controlled matcher retains the same search/query semantics and emitted
records. Construction skips an absent prefix table, avoids resetting dense
predecessor entries that are all rewritten, hashes block bytes directly, and
steps only over the indexed positions.

The full Boltha IPC screen improves **1.27893500x** by paired geometric mean,
95% CI **[1.26149694, 1.29661412]**, with identical complete wires. Five pairs
perform 1,024 complete writes after 256 warmups; CPU15, ReleaseFast/native,
libc, one batch of 16,384 nullable Int32/UTF8 rows. LZ4 control is 1.00276572x.
The earlier initialization-only candidate gains 1.14819063x and is rejected.

Twelve level controls pass their predeclared paired-geomean 0.98x floor.
Text/L1 remains weak: geometric mean 0.98283759x, median-time ratio 0.97713122x,
worst pair 0.95327986x and CI [0.95877487,1.00750422]. Do not describe this as
all-level statistical non-regression. Full controls and weak samples are retained.

Controlled Debug/ReleaseFast tests pass 24/24; baseline/candidate record
comparison covers 1,920 cases. The cold no-prefix IndexScratch probe saves
196,736 requested bytes; contexts with prior prefix capacity retain it.
Actual ELF .text is 400 bytes smaller. These are scoped measurements.

Boltha `cfb826c` integration is measured separately: five rounds give
**1.27959480x**, CI **[1.23898113, 1.32153977]**,
with byte-identical output. The integrated Boltha full gate passes 215/215
steps and 17546/17546 tests, exit 0. The Vort `test/check/check-wasm` gate completes with **573/573 steps succeeded; 6535/6537 tests passed (2 skipped)**, exit 0. [Terminal receipt](vort-final-gate-terminal.json) and [complete original log](vort-final-gate.log.gz) preserve session `65441`.

The later Boltha `754e318` C Data repair passes a new project-wide gate:
215/215 steps, 17602/17602 tests, exit 0. Its
[validation archive](../../../../../boltha/docs/validation/arrow-cdata-zero-buffers-20261217/README.md)
retains the exact session `55199` command, full log and direct terminal receipt.
The measured IPC source epoch remains `cfb826c`.

The complete evidence lives in sibling Boltha at
[Boltha evidence archive](../../../../../boltha/docs/performance/arrow-ipc-zstd-index-20261217/README.md): both candidate source snapshots,
patches, raw timing/calibration samples, wire fixtures, independent peer readback,
profile, manifests and final integration receipts. This directory preserves
acceptance summaries and the production patch. It does not claim industry
leadership; current-source and broader corpus work remains necessary.

## Archive replay

[Archive notes](archive-notes.md) identify original candidate and integration metadata. `python3 verify_archive.py` checks the copied summaries, paired samples, byte-preserving compressed patches, relative links and checksums without compiling or timing. It also checks the complete sibling Boltha evidence archive.
