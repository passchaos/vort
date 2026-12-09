# Brotli block-switch tree reset, 2026-12-09

This campaign measures the block-switch initialization change committed as
`e46076c`. The probe was built from the current worktree with
`zig build build-decode-compare -Dcpu=skylake+pku+sgx`.

## Method

- `python3 tools/decode/matrix.py --probe zig-out/bin/vort-decode-compare
  --references docs/performance/decode/current-baseline-20261208/references.json
  --corpus ~/Work/corpora/silesia-20261025/files --out-dir ...
  --lifecycles cold`, default sizes, rounds, warmup, children and bootstrap.
- Same pinned references as December 8: libdeflate 1.26, libzstd 1.6.0,
  libbrotli 1.2.0.
- 216 cold rows completed in 334.1 s after fixture freezing. Fixtures and
  per-row child reports are regenerated per campaign and not committed.
- Host: Core i7-10700K, logical CPU 15, `powersave` governor. Development-host
  observation, not dedicated-host acceptance.

## Results

Vort time divided by reference time; lower is better. Baseline is the
[December 8 cold baseline](../current-baseline-20261208/README.md); the
"vs prior" column compares with the preceding copy-unroll campaign, which is
the same source without this change.

| Group | Baseline | New | Delta | vs prior | 95% CI (new) |
| --- | ---: | ---: | ---: | ---: | --- |
| Brotli 64 KiB | 1.2333 | 1.2180 | **-1.24%** | -1.26% | 1.2152-1.2208 |
| Brotli 1 MiB | 1.1516 | 1.1518 | +0.02% | -0.08% | 1.1495-1.1541 |
| Brotli full | 1.2183 | 1.2163 | -0.17% | +0.07% | 1.2138-1.2187 |
| Deflate 64 KiB | 1.1693 | 1.1670 | -0.20% | +0.11% | 1.1653-1.1689 |
| Deflate 1 MiB | 1.1077 | 1.1113 | +0.33% | +0.21% | 1.1083-1.1143 |
| Deflate full | 1.1474 | 1.1428 | -0.40% | +0.15% | 1.1389-1.1465 |

Largest Brotli rows:

| Row | Baseline | New | Delta |
| --- | ---: | ---: | ---: |
| Brotli `nci` 64 KiB q6 | 1.509 | 1.432 | -5.1% |
| Brotli `xml` 64 KiB q6 | 1.387 | 1.338 | -3.5% |
| Brotli `nci` 64 KiB q11 | 1.549 | 1.503 | -3.0% |
| Brotli `xml` 64 KiB q11 | 1.462 | 1.424 | -2.6% |
| Brotli `x-ray` 64 KiB q11 | 1.108 | 1.135 | +2.4% |
| Brotli `x-ray` 1 MiB q11 | 1.276 | 1.316 | +3.1% |
| Brotli `dickens` full q6 | 1.116 | 1.153 | +3.3% |

The negative rows are within the cross-campaign row noise floor established in
the block-state note; the group statistics and the repeated `nci`/`xml` wins
are the claimed effect. The Zstd groups show their cumulative session gains
and are unchanged by this patch (the code path is Brotli-only).

## Files

`summary.json`, `matrix.csv` and `manifest.json.gz` keep the statistics, rows
and frozen source/probe/reference provenance.

## Verification completed, 2026-12-09

`zig fmt --check src/br.zig` and the full `zig build -j2 test check
check-wasm --summary all` gate completed successfully. After rebasing on
`origin/main`, repeating the gate with the original `--seed 0x6a95162`
reported **426/426 steps succeeded**, reusing the successful main test run.
The source manifest's 2,330 file hashes, the probe hash, and all five pinned
reference-library hashes match the measured artifacts. This verifies source
identity and correctness; it does not upgrade the development-host performance
observation to dedicated-host acceptance.
