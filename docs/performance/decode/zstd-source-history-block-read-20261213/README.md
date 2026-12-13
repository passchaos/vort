# Zstd Source callback blocks with history output

This candidate keeps whole-payload reads in the history-output routes.
The staged route keeps its original reads. A source explicitly opts
into block reads, and each bounded read targets idle staging. The
resident sequence executor consumes the same bytes as any paged
fallback. Both output routes retain their existing capacities.
[First pilot and staged screen](../zstd-source-block-read-pilot-20261213/README.md)

## Independent history-output result

CPU 5 and sibling 13 qualify all 24 full-file Silesia L3/L19
conditions. The ReleaseFast x86-64 probes use one i7-10700K thread,
Zig 0.16.0, and `skylake+pku+sgx`. They use the identical frozen
wire, 64 KiB callback caps and warmed retained workspaces. The
libzstd 1.6.0 streaming reference also reads from callbacks. Every
child checks output bytes, progress, canaries, and per-decode counts.

| Conditions | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| 24 history-output files | 516.26 | 783.00 | 1,130.24 | 1.51667x | [1.51003, 1.52276] |

The candidate reaches 69.28% of libzstd. Every target case improves.
The lowest case is full-file `x-ray` L3 at 1.04571x and 41.97% of
libzstd. Its large four-stream literal blocks still use the paged
kernel when the decoded literals exceed the caller page.
[Per-case rates, callbacks, allocations, and executable identities](aggregate.json)

## Controls

The ordinary groups run on CPU 14 and sibling 6. The first resident
attempt on CPU 9 rejects all eight windows in its first batch under
the sibling-activity threshold. CPU 11 and sibling 3 complete the
resident matrix. The archive retains the original and replacement
records.

| Controls with block reads disabled | Rows | Candidate / baseline | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary history output, full files | 24 | 1.00584x | 3 |
| Ordinary staging, full files | 24 | 1.00658x | 2 |
| Ordinary staging, 1 MiB | 24 | 0.99503x | 2 |
| Ordinary staging, 64 KiB | 24 | 1.00092x | 0 |
| Resident, linear | 4 | 0.98308x | 1 |
| Resident, wrapped | 20 | 1.00965x | 2 |

CPU 12 repeats the ten low rows independently using four AB and four
BA process pairs per condition. The point estimates range from
0.98862x to 1.04119x. The lowest is ordinary history output
`webster` L19, with paired interval [0.96818, 1.00998]. In the original
0.88591x estimate for that case, the separately timed libzstd
comparison also drops to 0.80514x.
[Repeat estimates and all rejected windows](aggregate.json)

## Validation and staged coverage

The candidate passes 21/21 ReleaseSafe build steps and 346/346 counted
tests across the native and i386 Source targets, plus the WASI runner.
The raw archive contains the targeted test log, including the
short-read and retry witness, and the exact benchmark patch. The
rebased release candidate has the same source digest as the measured
build. The split repository gate covers 6,274 root indices, with
6,272 passes and two configuration-dependent skips. The
`check check-wasm` run passes 568/568 steps and 250/250 tests.
The pinned libzstd differential passes all 11 steps. The published
revision `3bd5c26` has the same source digest and passes all 96
ReleaseSafe Source tests after rebase.
[Release validation](release-validation.json)

The earlier frozen-wire inventory contains 7,153 blocks. With 64 KiB
sequence and literal pages, 6,454 blocks fit the stored payload plus
the minimum reverse page and satisfy the resident Huffman/FSE format
admission rules. Those blocks cover 389,182,642 of 423,877,160
decoded bytes, or 91.82%. This is format coverage for testing a
separate staged sequence kernel.
[Original inventory](../zstd-source-wrapped-block-layout-20261213/README.md#remaining-measured-coverage)

## Replay

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-history-block-read-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
