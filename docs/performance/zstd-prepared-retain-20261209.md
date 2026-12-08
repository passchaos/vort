# Zstd prepared-decoder retain flag, 2026-12-09

The prepared decoder path (`decodeRawOrRleZstandardFrameIntoBufferWithSequenceWorkspace`)
reused the shared block executor but left `frame_state.retain_sequence_tables`
at its default `true` for every block. The cold one-shot frame loop already
sets that flag from `nextBlockMayUsePreviousSequenceTables`, so cold frames
skipped the previous-table snapshot when the next block cannot use
Repeat_Mode while warmed frames paid it on every compressed block. On
block-heavy L3 rows this was the remaining prepared-versus-cold deficit
identified in the block-state note.

## Landed change

Set the same flag in the prepared frame loop before each compressed block,
mirroring the cold loop. Repeat offsets remain committed unconditionally; the
flag only gates the table snapshot. The cold code path is unchanged.

Measured with two prepared-only campaigns
([baseline](decode/zstd-prepared-retain-baseline-20261209/README.md) and
[fixed](decode/zstd-prepared-retain-20261209/README.md), 144 rows each):

| Group | Baseline | Fixed | Delta |
| --- | ---: | ---: | ---: |
| Zstd prepared 64 KiB | 1.0891 | 1.0905 | +0.13% |
| Zstd prepared 1 MiB | 1.2231 | 1.2126 | -0.86% |
| Zstd prepared full | 1.2137 | 1.2037 | -0.83% |

All 36 Zstd prepared rows 1.1737 -> 1.1675 (-0.52%); Deflate prepared
controls within 0.2%. `mozilla` 1 MiB L3 prepared drops 1.468 -> 1.394
(-5.0%). The 64 KiB group is neutral because a single-block frame is terminal.

## Next

The prepared 1 MiB group (1.2126) is now close to the cold group (1.2113).
The remaining Zstd gap is the per-sequence executor on level-19 rows, where
the annotated dense loop still spills registers; the next attempt should
change the sequence state or copy shape rather than add another loop variant.
