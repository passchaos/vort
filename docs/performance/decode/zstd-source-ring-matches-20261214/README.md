# Zstd Source short vector copies from the history ring

The staged-only experiment `06f9b25` improved eight focused rows
by 2.73% on the whole-sequence-page baseline. This follow-up,
`e4861ec`, also copies short matches from a contiguous portion of
the published history ring. It uses one 16-byte move only if the
source vector precedes the ring's logical end, fits before the
physical wrap, and the destination fits the admitted block output
ceiling. The checked paths handle seam crossings, unavailable
history, dictionary matches, and overlapping matches that start
within 16 bytes of the logical end. The optimization runs only in
fresh staged blocks using the whole sequence page.
[Staged-only experiment](../zstd-source-current-stages-20261213/README.md#staged-short-vector-experiment)

The ReleaseSafe Source suite passes 98/98 tests. The existing
short-vector test also exercises six history lengths, wrapped and
partial rings, unavailable back distances, and guarded output at
the exact ceiling. The ReleaseFast probe is built in 11/11 steps
from a dedicated Zig cache.

Defined Zstd text grows 158 bytes versus the whole-sequence-page
probe, and 110 bytes versus the staged-only short-vector probe.

## Target comparisons

Every comparison pairs the same frozen Silesia L3 and L19 wires,
warmed caller-owned workspaces, I/O caps of 64 KiB, one
i7-10700K thread, Zig 0.16.0 ReleaseFast on `skylake+pku+sgx`,
and pinned libzstd 1.6.0. The workload is Source input through
staged decode to a sink. Child reports check exact decoded bytes,
canaries, source consumption, callback counts, and retained
workspace sizes. Ratios represent complete timed operations.

The eight-row screen improves 5.28% versus the whole-sequence-page
baseline. The 24-condition full-file matrix improves 8.97%
[1.08618, 1.09318]. Its weakest result is 1.01597x. The group
reaches 56.88% of libzstd. `x-ray` L19 improves 21.79% and reaches
60.71% of libzstd. `ooffice` L19 improves 12.83% and reaches
52.14%. Independently collected data also compare the staged-only
binary directly to isolate the ring extension.

| Full-file matrix | Whole page MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Initial | 585.24 | 637.71 | 1121.08 | 1.08965x | [1.08618, 1.09318] |
| Independent | 588.78 | 642.12 | 1143.87 | 1.09058x | [1.08490, 1.09604] |

The independent matrix reaches 56.14% of libzstd. Its low
`nci` L19 estimate is 0.97132x [0.92099, 1.02335], compared
with 1.01597x in the initial matrix. The direct eight-row
comparison gains 2.78% over the staged-only prototype.
The direct full-file subset gains 4.14%, including 6.43% on
`sao` L3 and 5.45% on `ooffice` L19. The direct 64 KiB subset
gains 0.25%, consistent with the limited previously published
history at that size.

These are ordinary staged Source-to-sink results. The
[buffered Huffman trial](../zstd-source-huffman-spans-20261214/README.md)
measures a different input contract and its throughput ratios
describe that contract.

## Smaller inputs and control outcomes

| Additional control | Cases | Geometric mean | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary staged, 1 MiB | 24 | 1.09708x | 0 |
| Ordinary staged, 64 KiB | 24 | 1.06326x | 2 |
| Ordinary history output | 24 | 1.00746x | 1 |
| Buffered staged, full file | 24 | 1.01840x | 3 |
| Buffered staged, 1 MiB and 64 KiB | 48 | 1.00628x | 4 |
| Buffered history output | 24 | 0.99832x | 4 |
| Resident linear and wrapped | 24 | 0.99851x | 3 |

The full-file `nci` L19 low value from the confirmation run
retimes at 1.02910x. Ordinary history output and the buffered
staged low rows also clear 0.98x on independent retiming.
Ordinary 64 KiB `nci` and `xml` L19 reproduce at 0.94879x and
0.94922x, respectively. Their paired intervals remain below
0.98x. The first trial stays experimental. The final seven
history and resident low estimates lack independent retimes.
A compiler from the next experiment was active during the
remaining history rechecks and the driver rejected those
windows. The raw ledgers retain the interruptions.

## Block admission and loop isolation

The first admission variant `cc1d092` enables vectors only when
prior output is already in history. It keeps both compiled loops
in one function. The function grows from 2,842 bytes in the
whole-page baseline to 5,564 bytes. Full-file staged throughput
improves 8.65%, but the two 64 KiB regressions persist.

The isolated variant `f2b8c4d` moves the two specializations into
different functions. The first-block function returns to 2,842
bytes and the history function measures 3,000 bytes. The baseline
and isolated first-block function have different normalized
instruction hashes and load offsets despite equal sizes. The
same two cases independently measure 0.98986x for `nci` and
0.99905x for `xml`. The isolated candidate improves the complete
24-row full-file matrix by 8.75% [1.08257, 1.09237] and reaches
56.72% of libzstd. Its weakest full-file result is 0.98623x.
The executable adds 3,058 bytes of defined Zstd text, 1.25%
relative to the whole-page baseline.

All three variants pass 98/98 ReleaseSafe Source tests. The
isolated candidate's expanded controls and portability checks
continue separately from these completed measurements.

## Replay

The raw archive retains probe digests, candidate patches, process
receipts, source/sink progress, rejected windows, and per-row
elapsed times. Run from a checkout containing the frozen decode
helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-ring-matches-20261214
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
```
