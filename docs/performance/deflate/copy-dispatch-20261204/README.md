# Deflate copy dispatch tests the common short match first, 2026-12-04

This increment reorders the match copy dispatch in the Deflate semantic loop
and measures it with the three-child harness against the
[Brotli inlining matrix](../../br/decode-inline-helpers-20261203/README.md)
on `fc467b9b`, whose only source difference is this change. It changes no
wire bytes, no ratio and no public behavior.

## Change

In `decodeDynamicBlockIntoLinearMode` the match path reached the usual case,
a match of at most 16 bytes at a distance of at least 16 with room for the
16-byte copy, only after six comparisons: distance one, `distance >= length`,
`distance > out_pos`, length within the output, then the three copy
conditions. Commit `f115212e` tests that case first, so it needs four.

The new branch is a strict subset of the old `distance >= length` branch:
`distance >= 16` implies `distance >= length` when `length <= 16` and
excludes the distance-one RLE path. The `InvalidMatch` check stays, the
headroom check stays because paired literals may have spent part of the
loop's 16-byte allowance, and every other case keeps its old order and
errors. The `inline_non_overlap` and `rle1_distance` specializations take
their own `comptime` branches, and the resumable window path returns
`need_output` before the dispatch, so neither changes.

## Results

Three-child matrix on `f115212e`, probe
`3ce65aa67aa297ad7c8172197fa22e48802edc3ea65f8ac37558bfa21efc5c9c`, against
`fc467b9b`:

| Matched cold API | `fc467b9b` | This increment | Vort MiB/s |
| --- | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 68.59% | **70.27%** (CI 70.15%–70.39%) | 881.2 → 904.5 |
| Zstd / libzstd 1.6.0 | 79.11% | 79.14% | 1,111.4 → 1,115.2 |
| Brotli / libbrotli 1.2.0 | 81.84% | 82.13% | 393.8 → 395.8 |

| Deflate cold ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| `fc467b9b` | 65.90% | 70.12% | 69.83% |
| This increment | **68.23%** | 71.32% | 71.30% |

Vort batch time, new/old, geometric mean over the rows of each group:

| Codec | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Deflate | **0.9649** | 0.9786 | 0.9784 |
| Zstd | 0.9974 | 0.9975 | 0.9982 |
| Brotli | 0.9969 | 0.9968 | 0.9914 |

Reference times moved by less than 0.5% in every group. The 64 KiB group is
the declared target: **3.5% faster**, with the weakest Deflate row moving
from `reymont` 64 KiB L6 at 59.9% to `mr` 64 KiB L9 at **64.4%**. The best
rows are `mr` 64 KiB L6 at 0.912, `dickens` 64 KiB L9 at 0.922 and
`reymont` 64 KiB L9 at 0.928; the gain concentrates on highly compressible
inputs with many short matches. The five slowest Deflate rows sit at
0.998–1.011 with the reference moving the same way, and the two rows above
1.02 in the whole matrix, `nci` full L9 prepared and `zstd nci` 1 MiB L19,
also move with their reference. No control row is below 0.98x.

## Validation

- Main test step, ReleaseSafe, from a separate worktree on the same source:
  15/15 steps, **5949/5951 tests passed, 2 skipped, exit 0**. This covers the
  semantic decoder's public linear, distance-hole and rolling-window
  contracts, which live in the main `test` step.
- The package validates offline: 360 rows, 1,080 children, 2,160 selected
  measured pairs and all paired-child RSS sidecars.
- The full gate on `f115212e` (`zig build -j6 test check check-wasm
  -Doptimize=ReleaseSafe`, 02:06–05:07) passed: **426/426 steps, 6117/6119
  tests, 2 skipped, exit 0**, the same counts as the two gates before it.
  The log's two `failed command` lines are the known
  `source_reverse_wasm_gate.js` one and a nested `vort-tests --listen=-` one
  from a test that spawns the test binary; the Build Summary is authoritative.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz` and `test.log.gz` preserve the original
bytes. `aggregate.json` is derived by `verify.py`; `prepare.py` records the
child count; `ab.py` is the interleaved A/B runner used for the screen.
Offline validation from the measured revision's harness:

```sh
epoch=docs/performance/deflate/copy-dispatch-20261204
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" python3 "$epoch/verify.py" "$epoch"
```

Host and contract are those of the baseline: Intel i7-10700K, Linux
6.8.0-79-generic, children pinned to logical CPU 15, Zig 0.16.0 ReleaseFast,
`skylake+pku+sgx`, three fresh children per row with the least-delayed rule.
