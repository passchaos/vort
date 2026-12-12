# Zstd Source sequence execution in a wrapped block

The frame executor prepares a temporary compressed-block executor. A source
error discards that instance and retries the whole block. The candidate
uses local output progress for a wrapped reservation, keeping the same
sequence cursor, exact literal operations and wrapped match kernel. It
checks a block-relative output ceiling in the sequence loop. The existing
validator runs at the boundary to retain exact error precedence. Validation
and publication still occur after the complete block. The standalone
compressed-block executor continues to support mid-block resumption.
[Wrapped output layout](../zstd-source-wrap-20261213/README.md)

## Matched throughput

| Full-file condition | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: |
| All Silesia L3/L19 | 24 | 432.86 | 483.35 | **1.11665x** | **0.42823x** |
| Wrapped history admitted | 20 | 431.19 | 491.81 | 1.14058x | 0.43633x |
| Frame fits linear history | 4 | 441.28 | 443.20 | 1.00434x | 0.38992x |

The primary paired 95% interval is [1.11223, 1.12116]. AB and BA
estimates are 1.11098x and 1.12235x. The lowest primary point estimate
is 0.98460x for `ooffice` full-file L19, a frame using the linear history
path. Its paired interval is [0.97302, 0.99568].

The baseline is the Source code in `b42546c`. Both sides provide the same
history capacities, including the two extra maximum blocks on primary rows.
The comparisons use warmed retained contexts, 64 KiB source and sink
callback caps and one logical CPU of the i7-10700K development host. Vort
uses Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` and `skylake+pku+sgx`.
The corpus and libzstd 1.6.0 revision are identical to the published
wrap campaign. Absolute compressed sizes, context and buffer capacities,
and child peak RSS are recorded in the retained measurements.

A CPU 2 run ended after eight attempts failed the third batch's 1% SMT
sibling limit. It is preserved. A fresh CPU 15 run completed all 24
conditions. On that CPU one attempt was rejected for sibling occupancy
above the limit. The driver uses the first eligible interval for each
predeclared batch, independently of the timings.

## Controls and adoption

| Control | Rows | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: |
| 64 KiB history as output | 24 | 0.99931x | [0.99779, 1.00075] |
| 1 MiB history as output | 24 | 0.99759x | [0.99535, 0.99983] |
| Full-file default Source | 24 | 0.99831x | [0.99378, 1.00250] |

The controls use the ordinary history capacities on both sides. All eight
rows with an initial point estimate below 0.98x were repeated on CPU 1
with four AB and four BA process pairs each. Seven cleared the floor.

| Row | Initial ratio | Repeat ratio |
| --- | ---: | ---: |
| `sao` 64 KiB L19, history as output | 0.97053x | 0.98883x |
| `ooffice` 1 MiB L3, history as output | 0.97460x | 1.00742x |
| `dickens` full-file L19, default | 0.94663x | 0.97190x |
| `mozilla` full-file L19, default | 0.97256x | 0.99965x |
| `nci` full-file L3, default | 0.96660x | 1.00573x |
| `osdb` full-file L19, default | 0.96552x | 1.00820x |
| `xml` full-file L3, default | 0.96244x | 1.00777x |
| `x-ray` full-file L19, default | 0.97974x | 1.00856x |

The repeated default `dickens` L19 interval is [0.95334, 0.99112].
The libzstd reference in those same processes runs at 0.97201x of
its baseline-trial throughput. The default compressed executor has
the same symbol address and size in both probes. The wrapped body
grows from 5,336 to 8,950 bytes, and the byte-identical shared
`memcpyFast` implementation moves from an address divisible by 64
to 32 bytes past a 64-byte boundary. The reference adapter bytes also differ.
These observations leave the cause of the control loss unresolved.
The candidate remains in the archived patch pending a control
comparison with the wrapped loop placed independently.
[Aggregate and repeat results](aggregate.json)

## Validation and replay

The extended sink contract tests pass all 14 cases in native
ReleaseSafe and WASI. The extension covers late read errors and
truncation during a raw literal refill after a wrap, retry and
checksum completion, and quota versus malformed literal precedence
at exact arena capacity and capacity minus one. Rebuilding the
ReleaseFast probe with that test patch produces identical bytes.
The archive stores the measured candidate and test patch separately.

Run from a checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-wrap-sequences-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
python3 "$vort_copy/run-fresh-ab.py" --replay --out-dir "$vort_copy/primary-retry"
python3 "$vort_copy/run-fresh-ab.py" --replay --out-dir "$vort_copy/controls"
python3 "$vort_copy/run-fresh-repeat.py" --replay --out-dir "$vort_copy/weak-repeat"
python3 "$vort_copy/summarize-fresh.py" "$vort_copy" "$vort_copy/replay-model" |
  cmp - "$vort_epoch/aggregate.json"
```
