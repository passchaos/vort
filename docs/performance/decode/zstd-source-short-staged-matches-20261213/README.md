# Zstd Source exact short-match pilot

This candidate selects the existing exact 3, 4–7 and 8–15-byte copy
kernels for non-overlapping matches inside the current staged block.
The sequence loop checks that the offset reaches into staged output
and that the length is at most the offset. The earlier length and
capacity admission still bounds the copy. The callable fallback
handles overlap, external history and longer lengths.
[Staged production baseline and frozen-wire match census](../zstd-source-staged-production-20261213/README.md)

## Measured target

| Default Source group | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| Full file | 24 | 469.54 | 462.07 | 0.98410x | [0.97970, 0.98841] |
| 1 MiB plaintext | 24 | 492.67 | 488.59 | 0.99171x | [0.98918, 0.99432] |
| 64 KiB plaintext | 24 | 457.24 | 448.71 | 0.98134x | [0.97994, 0.98279] |

Twenty-nine target rows have a point estimate below 0.98x. The lowest
is `dickens` 64 KiB L3 at 0.92517x, followed by full-file `xml` L3
at 0.92550x. The exact-copy patch and raw results are archived as an
unsuccessful screen.

The comparison pins the measured `7599828` executable, libzstd 1.6.0
and the frozen Silesia L3 and L19 streams. Both sides use the same
64 KiB callback caps and workspace capacities, warmed retained
contexts and one logical CPU of an i7-10700K. The ReleaseFast probes
use Zig 0.16.0 for `x86_64-linux-gnu` and `skylake+pku+sgx`.
CPU 10 supplies all 12 accepted batches. The raw archive retains
one rejected isolation attempt. Each measured child checks the
exact output, source consumption and callback counts.
[Exact estimates](aggregate.json)

## CPU sampling diagnostics

These percentages are self-cycle sample shares from the probe,
which runs both Vort and the reference in the same process. They
support hotspot selection alongside the paired throughput results.

| Profile | Staged compressed executor | `memcpyFast` | `copyNextDisjoint` |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB L3, base | 44.08% | 8.02% | 22.05% |
| `dickens` 64 KiB L3, exact short copies | 48.12% | 3.49% | 22.00% |
| `ooffice` full L19, base | 43.70% | 16.06% | 11.12% |

No samples were reported lost. In `dickens`, the memcpy share falls
while the staged compressed executor share rises. The literal
copy share stays near 22%. The next experiment can test retaining
the Huffman reservoir across literal runs to reduce repeated setup
in that path. The profile archive contains the exact arguments,
side reports and sampled perf data.

## Validation and replay

The short-copy contract checks lengths 3, 4, 7, 8, 15 and 16 at the
overlap and non-overlap boundaries and through external history.
The prototype passes the 520-test native, i386 and WASI Source and
history gate and the pinned libzstd source-to-sink differential.

Run from a checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-short-staged-matches-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
vort_run=$(cat "$vort_copy/selected-campaign.txt")
python3 "$vort_copy/run-controls.py" --replay --out-dir "$vort_copy/$vort_run"
python3 "$vort_copy/summarize-followup.py" "$vort_copy/$vort_run" |
    cmp - "$vort_epoch/aggregate.json"
```
