# Zstd prepared decoder retain flag, 2026-12-09

The prepared (warmed) Zstd decoder used the same block executor as the cold
path but never updated `retain_sequence_tables` per block, so it paid the
previous-table snapshot on every compressed block even when the next block
cannot use Repeat_Mode. The cold frame loop already computed that flag with
`nextBlockMayUsePreviousSequenceTables`; this campaign measures setting it in
the prepared frame loop too.

## Method

Two prepared-only campaigns with the same pinned references, corpus and tool
defaults:

- baseline: `--probe /tmp/vort-prof/base-head-probe`, worktree at `7c3a9d0`
  (before the one-line change), out-dir
  `decode/zstd-prepared-retain-baseline-20261209`;
- fixed: probe rebuilt from the changed worktree, out-dir
  `decode/zstd-prepared-retain-20261209`.

Both ran 144 prepared rows in about 175 s after fixture freezing. Fixtures and
per-row child reports are regenerated per campaign and not committed. Host:
Core i7-10700K, logical CPU 15, `powersave` governor; development-host
observation.

## Results

Vort time divided by reference time; lower is better.

| Group | Baseline | Fixed | Delta | 95% CI (fixed) |
| --- | ---: | ---: | ---: | --- |
| Zstd prepared 64 KiB | 1.0891 | 1.0905 | +0.13% | 1.0875-1.0936 |
| Zstd prepared 1 MiB | 1.2231 | 1.2126 | **-0.86%** | 1.2101-1.2151 |
| Zstd prepared full | 1.2137 | 1.2037 | **-0.83%** | 1.1989-1.2087 |
| Deflate prepared 64 KiB | 1.1691 | 1.1712 | +0.18% | 1.1684-1.1741 |
| Deflate prepared 1 MiB | 1.1098 | 1.1116 | +0.16% | 1.1092-1.1143 |
| Deflate prepared full | 1.1446 | 1.1459 | +0.11% | 1.1415-1.1504 |

All 36 Zstd prepared rows: 1.1737 -> 1.1675 (-0.52%). Largest rows:

| Row | Baseline | Fixed | Delta |
| --- | ---: | ---: | ---: |
| Zstd `mozilla` 1 MiB L3 prepared | 1.468 | 1.394 | -5.0% |
| Zstd `samba` full L3 prepared | 1.225 | 1.183 | -3.5% |
| Zstd `sao` 1 MiB L3 prepared | 1.482 | 1.439 | -2.9% |
| Zstd `osdb` full L19 prepared | 1.189 | 1.222 | +2.7% |

The 64 KiB group is neutral because a single-block frame is terminal, so the
flag never changes the snapshot decision there. Deflate controls stay within
0.2%. The cold frame loop and its code path are unchanged.

## Files

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and frozen source/probe/reference provenance.
