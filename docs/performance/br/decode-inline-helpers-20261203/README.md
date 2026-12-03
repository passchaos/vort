# Brotli per-command decode helpers inlined, 2026-12-03

This increment inlines the per-command helpers on the Brotli decode path and
measures the result with the three-child harness against the
[2026-12-03 baseline](../../modern-decode-refresh-20261203-children/README.md).
It changes no wire bytes, no ratio and no public behavior.

## Why full-file Brotli was slow

The [2026-11-25 diagnostic](../../decode-hotspots-main-20261125/README.md)
showed Vort at 104% of libbrotli on `mozilla` 1 MiB q11 but 49% on the full
file, with the same per-byte cost on full q6 and 1 MiB q11 while libbrotli
sped up on q6. The samples put Vort's work in three to four functions per
command where libbrotli has one `ProcessCommands` frame:

| Per command | Call chain before |
| --- | --- |
| Command symbol | executor → `readCommandSymbolAny` → `commandPrefixForDecode` → `decodePrepared` |
| Distance | executor → `readMinimalDistance` → `ensureDistanceBlock` / `distancePrefixForDecode` → `decodePrepared` → `resolveShortDistance` → `resolveShortInto` |

Seven to eight nested calls for every command, each with its own frame and
register spills, and about 3.5 million commands in full `mozilla`.

## Change

Commit `fc467b9b` marks `decodePrepared`, `commandPrefixForDecode`,
`distancePrefixForDecode`, `ensureDistanceBlock`, `resolveShortDistance` and
`readPreparedDistance` `inline`, and forces `readCommandSymbolAny` and
`readMinimalDistance` inline only inside
`processWideExternalLiteralLookupCompressedPayloadCore` with
`@call(.always_inline, ...)`. Block switches, packed-tree expansion and the
long-code fallback stay out of line.

Two variants were rejected on the way:

- Inlining `resolveShortInto` as well made the paired literal executor 4.1%
  slower on `x-ray` 1 MiB q6 (99.49 → 103.60 ms, reference unchanged). Its
  existing `noinline` is deliberate and stays.
- Forcing the two readers inline in every executor produced the same `x-ray`
  regression; only the wide external-literal executor benefits from it.

## Results

Three-child matrix on `fc467b9b`, probe
`89b39d331ccff6b0baa461703396b2521cf8ed472c4de17dc8f41491cedee3d2`, against
the baseline on `9fe7daeb`:

| Matched cold API | Baseline | This increment | Vort MiB/s |
| --- | ---: | ---: | ---: |
| Raw Deflate / libdeflate 1.26 | 68.60% | 68.59% | 880.4 → 881.2 |
| Zstd / libzstd 1.6.0 | 79.02% | 79.11% | 1,107.8 → 1,111.4 |
| Brotli / libbrotli 1.2.0 | 81.15% | **81.84%** (CI 81.73%–81.96%) | 388.6 → 393.8 |

| Brotli cold ratio | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Baseline | 78.81% | 86.18% | 78.66% |
| This increment | 78.81% | 86.19% | **80.71%** |

Vort batch time, new/old, geometric mean over the rows of each group:

| Codec | 64 KiB | 1 MiB | Full file |
| --- | ---: | ---: | ---: |
| Brotli | 0.9964 | 0.9967 | **0.9675** |
| Zstd | 0.9975 | 0.9971 | 0.9943 |
| Deflate | 1.0018 | 0.9986 | 0.9955 |

Reference times moved by less than 0.8% in every group. The full-file Brotli
group is the declared target: **3.25% faster**, with the weakest row
`mozilla` q11 at 0.905 (49.1% → **52.9%** of libbrotli) and `mozilla` q6 at
0.871 (61.4% → 70.0%). `mr` q6 0.901, `ooffice` q6 0.884 and q11 0.889,
`samba` q6 0.855 and q11 0.946. The 64 KiB and 1 MiB Brotli groups and both
other codecs are controls and stay within noise.

Eight matrix rows showed Vort time more than 2% above the baseline. Four are
Deflate rows and one a Zstd row, whose code did not change; interleaved
re-measurement of `zstd/nci/full/19` prepared gave 0.974. The Brotli control
`sao` full q6 re-measured at 1.002 and `x-ray` 1 MiB q6 at 0.999. No control
row is below 0.98x.

## Validation

- Focused Brotli tests, ReleaseSafe: 1755/1758 pass at the measured commit.
  The two failures are `checksum.test.CRC-32 PCLMUL runtime dispatch reaches
  the linked object on a capable host` and its SSE4.2 twin; `test-br` built
  `br_tests_mod` without the CRC kernel objects, which only `vort_mod`,
  `vort_mod_releasefast` and `tests_mod` linked. They are unrelated to this
  change. Linking the kernels into `br_tests_mod` brings the focused step to
  1757/1758 with one skip.
- The package validates offline: 360 rows, 1,080 children, 2,160 selected
  measured pairs and all paired-child RSS sidecars.
- The full gate on `fc467b9b` (`zig build -j6 test check check-wasm
  -Doptimize=ReleaseSafe`, cold cache, 22:04–01:34) passed: **426/426 steps,
  6117/6119 tests, 2 skipped, exit 0**, identical to the previous gate at
  `0ab52d37`. The log's two `failed command` lines are the known
  `source_reverse_wasm_gate.js` one and a nested `vort-tests --listen=-` one
  from a test that spawns the test binary; the Build Summary is authoritative.

## Artifacts and reproduction

`manifest.json.gz`, `probe.gz`, `raw-rows.tar.gz`, `summary.json`,
`matrix.csv.gz`, `matrix.log.gz` and `test-br.log.gz` preserve the original
bytes. `aggregate.json` is derived by `verify.py`; `prepare.py` records the
child count; `ab.py` is the interleaved A/B runner used for the variant
screens. Offline validation from the measured revision's harness:

```sh
epoch=docs/performance/br/decode-inline-helpers-20261203
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" python3 "$epoch/verify.py" "$epoch"
```

To repeat the A/B of two probe builds on selected rows:

```sh
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/ab.py" MANIFEST PROBE_OLD PROBE_NEW brotli/mozilla/full/6@cold brotli/x-ray/1048576/6@cold
```

Host and contract are those of the baseline: Intel i7-10700K, Linux
6.8.0-79-generic, children pinned to logical CPU 15, Zig 0.16.0 ReleaseFast,
`skylake+pku+sgx`, three fresh children per row with the least-delayed rule.
