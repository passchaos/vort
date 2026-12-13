# Zstd Source fused staging with independent replay

This candidate restores the ordinary sequence driver source and replays
failed buffered trials through the existing resumable executor. The
checked replay shares the prepared entropy tables and the original
buffered bytes. It receives the prefix of the sequence page that
does not overlap the immutable payload. The fast path retains the
original block-publication boundary and existing workspace capacities.

The two measured executables use the candidate source based on
`06b2b47` and the source-equivalent history-output baseline.
The local patch is saved as `ee5f333`. Earlier measurements cover
the initial pilot and the inlining regression.
[Pilot](../zstd-source-fused-staging-pilot-20261213/README.md) · [Inlining screen](../zstd-source-fused-staging-inline-20261213/README.md)

## Matched buffered staging

Every comparison uses the same frozen Silesia L3/L19 wire, 64 KiB
callback caps, warmed reusable contexts, and a pinned libzstd 1.6.0.
Zig 0.16.0 ReleaseFast uses x86-64 and `skylake+pku+sgx`. Runs
use one i7-10700K thread, validated plain bytes, guard regions,
and matched workspace sizes. The eight-row screen on CPU 4 reaches
1.36359x. CPU 2 with sibling 10 runs the complete buffered-staging
matrix.

| Output size | Rows | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Full file | 24 | 463.95 | 638.27 | 1,139.96 | 1.37573x | [1.36885, 1.38315] |
| 1 MiB | 24 | 490.45 | 684.28 | 1,288.67 | 1.39523x | [1.39208, 1.39860] |
| 64 KiB | 24 | 454.23 | 777.71 | 1,318.14 | 1.71215x | [1.70887, 1.71553] |
| All | 72 | 469.30 | 697.73 | 1,246.42 | 1.48676x | |

The geometric mean is 55.98% of libzstd. The weakest target is
full-file `x-ray` L3 at 0.98806x. The aggregate retains the prior
0.99651x screen result and the exact comparison intervals.
Mixed read requests fall from 415,298 to 28,653. Both binaries
produce 450,615,848 decoded bytes in 10,496 sink calls.

## Controls

CPU 10 qualifies 60 ordinary controls. Sibling activity rejects
eight attempts at the next batch. CPU 1 runs the remaining 36,
without replacing any previously qualified row. CPU 11 measures the
24 buffered history controls and CPU 12 measures the 24 resident
linear and wrapped controls.

| Control | Rows | Candidate / baseline | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary history output | 24 | 1.00594x | 4 |
| Ordinary staged full | 24 | 1.00649x | 3 |
| Ordinary staged 1 MiB | 24 | 0.99658x | 4 |
| Ordinary staged 64 KiB | 24 | 0.98724x | 4 |
| Buffered history output | 24 | 1.00269x | 2 |
| Resident linear | 4 | 0.97368x | 1 |
| Resident wrapped | 20 | 1.00101x | 3 |

All 21 initially low controls clear 0.98x on an independent repeat.
The weakest final estimates are ordinary history `xml` full-file L19
at 0.98166x [0.97356, 0.98937], resident linear `sao` full-file L19
at 0.98184x [0.96961, 0.99338], and buffered history `ooffice` L19
at 0.98849x [0.97363, 1.00321]. Ordinary `mozilla` 1 MiB L3
moves from 0.97798x to 0.97831x and then to 1.00124x
[0.99523, 1.00846] on a different physical core. The archive includes
the first 13 qualified windows and the three replacement scenarios
from the interrupted ordinary independent repeat.

The original executor's sequence driver source remains identical.
Its compiled staged section is 4,353 bytes versus 7,243 for the
baseline. Exact ELF sizes and benchmark receipts are archived.

## Validation and replay

The local candidate passes 97/97 ReleaseSafe Source tests. The new
case verifies libzstd's expected bytes across a wrapped history copy,
overlapping matches, failed reads and retry, fallback on invalid
bitstreams and insufficient sequence space, checksum verification,
and guard regions. The native, i386 and WASI Source targets pass
21/21 build steps and 349/349 counted tests. The pinned libzstd
differential passes all 11 steps. Four frozen inputs also decode
byte-for-byte through 7-byte and 251-byte read and write callbacks
on the exact timed buffered-staging binary. The staged implementation ships in `663880a`. The split repository
gate covers 6,275 root indices, with 6,273 passes and two
configuration-dependent skips. The `check check-wasm` run passes
568/568 steps and 252/252 tests. The published revision has the same
verified source digest and passes all 97 ReleaseSafe Source tests
after rebase. [Targeted validation](validation.json) · [Release validation](release-validation.json)

Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-fused-staging-replay-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
