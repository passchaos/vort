# Zstd per-block sequence-state retention, 2026-12-09

This campaign measures the sequence-table snapshot change committed as
`3ab0b87`. The probe was built from the frozen worktree digest
`007be33b124bf14a0f29a8f20abe7bee7753e654012cf679a44ec476e0f30e67`
(base revision `0714415`) with
`zig build build-decode-compare -Dcpu=skylake+pku+sgx`.

## Method

- `python3 tools/decode/matrix.py --probe zig-out/bin/vort-decode-compare
  --references docs/performance/decode/current-baseline-20261208/references.json
  --corpus ~/Work/corpora/silesia-20261025/files --out-dir ...
  --lifecycles cold`, default sizes, rounds, warmup, children and bootstrap
  from the tool.
- Same pinned references as the December 8 baseline: libdeflate 1.26,
  libzstd 1.6.0, libbrotli 1.2.0.
- 216 cold rows completed in 333.7 s after fixture freezing. Fixtures and
  per-row child reports were regenerated for this campaign and are not
  committed; the manifest keeps every wire hash.
- Host: Core i7-10700K, logical CPU 15, `powersave` governor. Development-host
  observation, not dedicated-host acceptance.

## Results

Vort time divided by reference time; lower is better. Baseline is
[`../current-baseline-20261208`](../current-baseline-20261208/README.md).

| Group | Baseline | New | Delta | 95% CI (new) |
| --- | ---: | ---: | ---: | --- |
| Zstd 64 KiB | 1.1836 | 1.1906 | +0.59% | 1.1883-1.1931 |
| Zstd 1 MiB | 1.2322 | 1.2236 | **-0.70%** | 1.2211-1.2260 |
| Zstd full | 1.2202 | 1.2190 | -0.10% | 1.2156-1.2225 |
| Deflate 64 KiB | 1.1693 | 1.1711 | +0.15% | 1.1690-1.1732 |
| Deflate 1 MiB | 1.1077 | 1.1086 | +0.08% | 1.1058-1.1114 |
| Deflate full | 1.1474 | 1.1497 | +0.20% | 1.1452-1.1542 |
| Brotli 64 KiB | 1.2333 | 1.2350 | +0.14% | 1.2314-1.2386 |
| Brotli 1 MiB | 1.1516 | 1.1505 | -0.09% | 1.1482-1.1530 |
| Brotli full | 1.2183 | 1.2183 | 0.00% | 1.2149-1.2217 |

Largest row movements:

| Row | Baseline | New | Delta |
| --- | ---: | ---: | ---: |
| Zstd `mozilla` 1 MiB L3 | 1.6103 | 1.4171 | **-12.0%** |
| Zstd `ooffice` full L3 | 1.2309 | 1.1932 | -3.1% |
| Zstd `nci` full L19 | 1.2551 | 1.2210 | -2.7% |
| Zstd `samba` full L3 | 1.2093 | 1.1819 | -2.3% |
| Zstd `nci` 64 KiB L19 | 1.4716 | 1.5534 | +5.6% |
| Zstd `xml` 64 KiB L19 | 1.2669 | 1.2922 | +2.0% |

## Noise floor

Untouched Deflate rows moved between -1.7% and +4.9% and Brotli rows between
-3.3% and +2.8% across the two campaigns, while their group geometric means
stay within 0.6%. Any source edit reshuffles text layout in this binary, so
single-row cross-campaign deltas below roughly five percent are not evidence
of a codec change. Only group-level statistics and the twelve-percent outlier
above are claimed here.

## Files

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and frozen source/probe/reference provenance.

## Interpretation

The change removes per-block work that scales with the block count: a 12 KiB
predefined-spec zeroing and a previous-table snapshot when the next block
cannot use Repeat_Mode. It pays off on block-heavy L3 rows (the `mozilla`
1 MiB L3 cliff) and is neutral at group level elsewhere. It does not close
the remaining Zstd decode gap by itself; the next lever has to reduce work
that every row pays, such as FSE table construction or the literal loop.
