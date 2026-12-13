# Linear-history Source sequence pilot

The prototype extends the block-local sequence cursor from wrapped
history to the contiguous history reservation. Its exact-match copy
uses the existing contiguous prefix. Its output limit is computed once
per block. The checked growth path determines the precise error
when a sequence crosses that limit. The frame executor publishes
only a fully validated block and retries source faults from the block
boundary. The linear and wrapped compressed executors have separate
text sections.
[Route census and production wrapped executor](../zstd-source-wrapped-block-layout-20261213/README.md#remaining-measured-coverage)

## Matched linear-path screen

| Condition | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Four full-file linear L19 conditions | 4 | 449.68 | 512.86 | **1.14050x** | [1.12964, 1.15141] | 0.43913x |
| 1 MiB plaintext | 24 | 469.08 | 536.60 | **1.14393x** | [1.14141, 1.14629] | 0.41996x |
| 64 KiB plaintext | 24 | 399.23 | 459.98 | **1.15216x** | [1.14860, 1.15637] | 0.34755x |

The four full-file conditions are `ooffice`, `sao`, `reymont` and `xml`,
the linear-history conditions in the previous 24-row matrix. Full-file
`ooffice` L19 improves from 236.22 to 280.24 MiB/s, or 1.18633x.
`sao` L19 improves from 286.45 to 314.91 MiB/s, or 1.09936x.
The lowest ratio across the 52 rows is 1.04199x, on 64 KiB `x-ray` L3.
[Exact paired results](aggregate.json)

Both sides use identical history, staging and page capacities. The
baseline executable is the one timed for the production `71cf043`
wrapped change. The runner binds the same frozen Silesia wires and
libzstd 1.6.0. Vort uses Zig 0.16.0 ReleaseFast targeting
`x86_64-linux-gnu` and `skylake+pku+sgx`. The retained-context
benchmarks are single-threaded on an i7-10700K with 64 KiB source and
sink callback caps. The archive records encoded sizes and wire hashes,
workspace capacities, callbacks, exact output checks and process RSS.

The initial CPU 15 run obtained four qualifying batches before the
fifth exhausted its eight attempts at the 1% sibling threshold.
The complete fixed-order repeat on CPU 12 qualified all nine batches
and retains one rejected attempt. The accepted sibling busy fractions
range from 0% to 0.914%. Both campaigns are archived.

## Validation and replay

The prototype passes the 14-test Source sink contract checks under
native ReleaseSafe and WASI. Its source patch, probes' build
fingerprints and the raw screen are archived. Adoption needs paired
controls on the default path and the already optimized wrapped path,
followed by the full release verification.

Run from a checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-linear-sequences-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
python3 "$vort_copy/run-fresh-ab.py" --replay --out-dir "$vort_copy/primary-retry"
python3 "$vort_copy/summarize-linear.py" "$vort_copy/primary-retry" |
    cmp - "$vort_epoch/aggregate.json"
```
