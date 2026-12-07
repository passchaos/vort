# Current-source cold decode baseline, 2026-12-08

This is the current-source baseline for the next decoder optimization wave.
It repeats the December 6 method on the squashed tree plus the legacy
differential fixes. The legacy work does not touch the modern hot paths, so
these numbers also serve as the A/B control for the next experiment.

## Method

- Probe built from `1c4af02` with
  `zig build build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx`.
- `python3 tools/decode/matrix.py --probe zig-out/bin/vort-decode-compare
  --references references.json --corpus ~/Work/corpora/silesia-20261025/files
  --out-dir ... --cpu 15 --target-cpu skylake+pku+sgx --lifecycles cold
  --sizes 65536,1048576,full --rounds 6 --warmup 2 --children 3
  --iterations-64k 100 --iterations-1m 20 --iterations-full 1`.
- References: libdeflate 1.26, libzstd 1.6.0, libbrotli 1.2.0, the same pinned
  December 3 builds recorded in `references.json`.
- Corpus: twelve Silesia files, 64 KiB / 1 MiB / full, two levels per codec.
  The matrix ran 216 cold rows in 323.6 s after fixture freezing.
- Host: Core i7-10700K, logical CPU 15, `powersave` governor. This is a
  development-host observational baseline, not dedicated-host acceptance.

## Results

Vort time divided by reference time; lower is better.

| Codec | 64 KiB | 1 MiB | full | All 72 rows | Throughput |
| --- | ---: | ---: | ---: | ---: | ---: |
| Deflate / libdeflate 1.26 | 1.1684 | 1.1070 | 1.1458 | **1.1401** | 87.71% |
| Zstd / libzstd 1.6.0 | 1.1835 | 1.2326 | 1.2212 | **1.2123** | 82.49% |
| Brotli / libbrotli 1.2.0 | 1.2318 | 1.1513 | 1.2159 | **1.1992** | 83.39% |

Weakest rows:

| Codec and row | Time ratio | Throughput |
| --- | ---: | ---: |
| Zstd `mozilla` 1 MiB L3 | 1.6103 | 62.1% |
| Brotli `x-ray` 64 KiB q6 | 1.5869 | 63.0% |
| Brotli `nci` 64 KiB q11 | 1.5495 | 64.5% |
| Brotli `samba` full q6 | 1.5426 | 64.8% |
| Zstd `sao` full L3 | 1.4872 | 67.2% |
| Zstd `nci` 64 KiB L19 | 1.4716 | 68.0% |
| Deflate `mr` 64 KiB L6 | 1.2436 | 80.4% |

The December 6 candidate measured 82.30% Zstd, 83.17% Brotli and 87.62%
Deflate over the same 72-row scope. The current source is within noise of
that candidate; no hot-path change has landed since.

## Files

`summary.json`, `matrix.csv`, `manifest.json.gz` and `references.json` keep
the statistics, rows, frozen source/probe provenance and reference hashes.
Raw fixtures and the per-row child reports remain in
`/tmp/vort-decode-current-20261208/matrix` and are not committed.

## Next targets

The largest gaps are the Zstd 1 MiB rows (81.13% of libzstd) and the Brotli
64 KiB rows (81.18% of libbrotli). The recorded profiles attribute the Zstd
gap to the dense sequence executor and the Brotli gap to the
context-independent literal loop and its code layout. The next experiment
should target one of those loops and keep this matrix as the control.
