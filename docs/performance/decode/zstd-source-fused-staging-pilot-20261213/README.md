# Zstd Source fused staging pilot

This experiment buffers the compressed payload in the suffix of the
sequence workspace. The unoccupied prefix remains available for checked
replay. Both the trial and replay borrow the same bytes. The trial
reuses the resident FSE and literal loop, with cross-block matches
resolved by the existing staged history policy. Entropy tables, repeat
offsets, and retained history commit after successful block execution.

The baseline is the history-output candidate `06b2b47`. The baseline
probe was built from its source-equivalent patch on `39f0ce6`. Both
probes explicitly opt into block reads in the staged and history output
target comparisons. The ordinary and resident comparisons use their
original input modes.

## Staged output

The first eight cases improve 1.36062x geometric mean. `x-ray` L3
full-file measures 0.97831x there and 1.02628x in the complete
independent run. Its largest compressed payloads still go through
paged input. The complete 72-condition run uses CPU 13 with sibling 5.
The eight-case screen uses CPU 2 with sibling 10.

| Output size | Rows | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Full file | 24 | 463.81 | 646.69 | 1,148.45 | 1.39431x | [1.38862, 1.39998] |
| 1 MiB | 24 | 492.36 | 689.92 | 1,284.68 | 1.40125x | [1.39799, 1.40443] |
| 64 KiB | 24 | 456.76 | 778.29 | 1,319.54 | 1.70392x | [1.70033, 1.70730] |
| All | 72 | 470.73 | 702.88 | 1,248.66 | 1.49317x | |

This reaches 56.29% of libzstd across the staged rows. Vort's callbacks
fall from 415,298 to 28,653 reads. Both complete matrices yield
450,615,848 output bytes through 10,496 sink calls. Their retained
history, staging, literal and sequence workspace capacities match.

The probes use the same frozen Silesia L3/L19 wires, libzstd 1.6.0,
64 KiB callback caps, and warmed retained contexts. Zig 0.16.0
ReleaseFast targets x86-64 with `skylake+pku+sgx`, on one i7-10700K
thread. The driver verifies byte equality, guard regions, and exact
progress in both AB and BA process order. The archive retains every
rejected timing window. [Per-case timing and counts](aggregate.json)

## Controls and executable layout

| Control | Rows | Candidate / baseline | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary history output | 24 | 1.00928x | 1 |
| Ordinary staged full | 24 | 0.99740x | 3 |
| Ordinary staged 1 MiB | 24 | 0.99640x | 4 |
| Ordinary staged 64 KiB | 24 | 0.98557x | 7 |
| Buffered history output | 24 | 0.99912x | 3 |
| Resident linear | 4 | 0.99028x | 1 |
| Resident wrapped | 20 | 1.01236x | 0 |

The lowest ordinary row is 64 KiB `reymont` L3 at 0.94981x.
The lowest buffered history row is `mr` L19 at 0.83264x,
with the reference comparison in that row at 0.85005x.
The original staged executor's text section shrinks from 7,243 to
314 bytes as the compiler emits a separate 6,926-byte block executor.
These timings establish the complete binary's behavior. A separate
candidate will preserve inlining and repeat the comparison.
This pilot stays experimental.

## Correctness and replay

ReleaseSafe passes 97/97 Zstd Source tests. A new witness uses a
libzstd-validated wire with a window match that crosses the ring
wrap and continues into current output. It verifies exact capacity
and a one-byte shortage, an input read failure and retry, a malformed
terminal bitstream, the preserved sink prefix, and guarded storage.

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-fused-staging-pilot-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
