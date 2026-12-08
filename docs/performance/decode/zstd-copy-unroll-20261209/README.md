# Zstd copy-loop unroll, 2026-12-09

This campaign measures the 16-byte copy-loop unroll committed as `9d30b04`.
The probe was built from the frozen worktree at base revision `713a2c4`
(digest recorded in `manifest.json.gz`) with
`zig build build-decode-compare -Dcpu=skylake+pku+sgx`.

## Method

- `python3 tools/decode/matrix.py --probe zig-out/bin/vort-decode-compare
  --references docs/performance/decode/current-baseline-20261208/references.json
  --corpus ~/Work/corpora/silesia-20261025/files --out-dir ...
  --lifecycles cold`, default sizes, rounds, warmup, children and bootstrap
  from the tool.
- Same pinned references as the December 8 baseline: libdeflate 1.26,
  libzstd 1.6.0, libbrotli 1.2.0.
- 216 cold rows completed in 336.6 s after fixture freezing. Fixtures and
  per-row child reports are regenerated per campaign and not committed.
- Host: Core i7-10700K, logical CPU 15, `powersave` governor. Development-host
  observation, not dedicated-host acceptance.

## Results

Vort time divided by reference time; lower is better. Baseline is
[`../current-baseline-20261208`](../current-baseline-20261208/README.md).

| Group | Baseline | New | Delta | 95% CI (new) |
| --- | ---: | ---: | ---: | --- |
| Zstd 64 KiB | 1.1836 | 1.1758 | -0.66% | 1.1747-1.1769 |
| Zstd 1 MiB | 1.2322 | 1.2113 | **-1.70%** | 1.2085-1.2141 |
| Zstd full | 1.2202 | 1.2061 | -1.16% | 1.2024-1.2101 |
| Deflate 64 KiB | 1.1693 | 1.1657 | -0.31% | 1.1638-1.1674 |
| Deflate 1 MiB | 1.1077 | 1.1090 | +0.11% | 1.1071-1.1108 |
| Deflate full | 1.1474 | 1.1411 | -0.55% | 1.1377-1.1444 |
| Brotli 64 KiB | 1.2333 | 1.2335 | +0.01% | 1.2305-1.2362 |
| Brotli 1 MiB | 1.1516 | 1.1527 | +0.09% | 1.1513-1.1541 |
| Brotli full | 1.2183 | 1.2154 | -0.24% | 1.2126-1.2181 |

All 72 Zstd rows: 1.2119 -> 1.1976 (-1.17%), throughput 82.51% -> 83.50%.
Largest rows:

| Row | Baseline | New | Delta |
| --- | ---: | ---: | ---: |
| Zstd `mozilla` 1 MiB L3 | 1.6103 | 1.387 | -13.9% |
| Zstd `nci` full L19 | 1.2551 | 1.157 | -7.8% |
| Zstd `xml` 64 KiB L3 | 1.2994 | 1.221 | -6.1% |
| Zstd `nci` 64 KiB L19 | 1.4716 | 1.530 | +4.0% |
| Zstd `sao` 1 MiB L19 | 1.2820 | 1.318 | +2.8% |

Untouched control rows still move several percent in either direction across
campaigns (see the December 9 block-state note), so only the group statistics
and the large-row wins are claimed.

## Rejected: 4-way unroll

A 64-byte unroll of the same loops measured +1.4%..+2.9% against the 2-way
version on `dickens` 1 MiB L19 and `mozilla` 1 MiB L3 and was reverted.

## Files

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and frozen source/probe/reference provenance.
