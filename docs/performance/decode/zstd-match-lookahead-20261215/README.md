# Zstd Wide match lookahead, 2026-12-15

The eight-sequence lookahead candidate reached **0.983063x** current
Vort throughput on four targets (95% bootstrap interval
**[0.980145, 0.983559]**). Both SAO lifecycles fell below the 0.98x
floor. The three controls reached **0.999713x** geomean. The candidate
stays outside production.

| Scenario | Candidate / current Vort |
| --- | ---: |
| SAO full L3 cold | 0.968009x |
| SAO full L3 prepared | 0.963449x |
| Dickens 1 MiB L3 prepared | 1.005059x |
| Mozilla full L3 prepared | 0.996383x |
| NCI 64 KiB L19 cold | 1.002937x |
| X-ray 64 KiB L3 prepared | 0.999167x |
| XML 64 KiB L19 cold | 0.997045x |

The prototype decodes eight grouped sequences into a shadow cursor at
the start of the native Wide path. It checks that all rounded reads
fit in committed history and writes fit in the caller's actual
capacity. It prefetches match sources with offsets of at least 4 KiB
and reuses the original wide literal and match copy kernels. A
rejected batch preserves the state and complete output backing for
scalar replay. The final sequence uses the existing terminal path.
Encoded input that overlaps output uses the existing executor.

The 13-test ReleaseSafe invocation passed, including checks of the
complete backing, progress and rollback on an invalid match and on
a final lookahead read error. The ReleaseFast probe built. Nine
original-wire public API cases passed full output, guard and input
preservation checks. On the exact measured binary, a separate debugger
run saw **126 accepted calls out of the first 128** Wide batch calls on
SAO full L3 cold. Dickens 1 MiB L3 prepared made zero such calls in the
two decoder iterations and one priming decode. These debugger runs
were separate from all timing windows.

## History census

The existing sequence profiler walked 27 original wires. The rolling
eight-sequence statistic counts windows where all logical match source
ranges end at or before the first sequence's output position.

| Original wire | Windows using committed history | Matches with offset ≥4 KiB |
| --- | ---: | ---: |
| SAO full L3 | 415,222 / 427,697 (97.08%) | 364,233 / 429,839 (84.74%) |
| Dickens 1 MiB L3 | 117,511 / 122,353 (96.04%) | 97,982 / 122,409 (80.04%) |
| Mozilla full L3 | 1,868,329 / 3,295,493 (56.69%) | 1,407,937 / 3,305,011 (42.60%) |

The census includes every profiler-classified sequence route and
counts logical reads in overlapping windows. The prototype is limited
to native Wide, rounds match reads to 16 bytes, and stages consecutive
batches until the first rejection. Use the census to establish
opportunities for lookahead and the debugger observation to establish
actual candidate execution on SAO.

## Sampling and replay

The seven qualified rows retain 14 windows and 672 child reports,
including seven SMT rejections. Each window used eight balanced
outer pairs, three fresh children per side, and two warmup plus six
measured pairs per child. The first CPU with at most 1% sibling activity
qualified. Both diagnostic build trees were suspended for timing and
resumed at exit. The pinned default-ASM libzstd 1.6.0 reference,
original wire hashes and public API lifecycles use the same setup as
the [144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The screen used Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread and the i7-10700K development host.
The interval conditions on the observed windows and child selection.
Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-match-lookahead-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay recomputes the census, validates the original child reports
and reconstructs selection and timing results without executing a
codec. The raw archive preserves source, build and test receipts,
original fixture manifests and debugger observations.
