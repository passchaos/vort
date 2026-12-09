# Current-source decode baseline, 2026-12-09

Fresh full 360-row campaign on the current source after the Zstd per-block
state, copy-loop and prepared retain-flag changes. It is the authoritative
current baseline for the next decoder wave.

## Method

- Probe built from the current worktree (revision `d30808e` plus no code
  changes; the measured code is `02c1688`) with
  `zig build build-decode-compare -Dcpu=skylake+pku+sgx`.
- `python3 tools/decode/matrix.py --probe zig-out/bin/vort-decode-compare
  --references docs/performance/decode/current-baseline-20261208/references.json
  --corpus ~/Work/corpora/silesia-20261025/files --out-dir ...` with default
  sizes, lifecycles (cold and prepared), rounds, warmup, children and
  bootstrap.
- Same pinned references as December 8: libdeflate 1.26, libzstd 1.6.0,
  libbrotli 1.2.0.
- 360 rows completed in 508.5 s after fixture freezing. Fixtures and per-row
  child reports are regenerated per campaign and not committed.
- Host: Core i7-10700K, logical CPU 15, `powersave` governor. Development-host
  observation, not dedicated-host acceptance.

## Results

Vort time divided by reference time; lower is better.

| Codec and lifecycle | 64 KiB | 1 MiB | full | All rows | Throughput |
| --- | ---: | ---: | ---: | ---: | ---: |
| Deflate cold | 1.1671 | 1.1096 | 1.1442 | **1.1401** | 87.71% |
| Deflate prepared | 1.1717 | 1.1119 | 1.1462 | 1.1430 | 87.49% |
| Zstd cold | 1.1688 | 1.2086 | 1.2046 | **1.1939** | 83.76% |
| Zstd prepared | 1.0844 | 1.2098 | 1.2111 | 1.1668 | 85.70% |
| Brotli cold | 1.2369 | 1.1529 | 1.2164 | **1.2015** | 83.23% |

Against the December 8 cold baseline the Zstd group moved 1.2123 -> 1.1939
(-1.52%); Deflate and Brotli are within cross-campaign noise. The Zstd
prepared group is 1.1668 against 1.1737 before the retain-flag change.

## Files

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and frozen source/probe/reference provenance.
