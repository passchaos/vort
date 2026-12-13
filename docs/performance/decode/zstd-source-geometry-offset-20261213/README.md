# Zstd resident geometry-specific short matches and early offsets

Two independent patches start from the measured block-local
repeat-offset candidate. The first emits separate resident
sequence loops for linear and wrapped histories. The short
non-overlap copy helper runs only in the wrapped loop for
lengths 4–15. The linear loop uses the existing copy algorithm.
The second patch resolves the distance immediately after
reading its extra bits. Literal length code zero has base zero
and no extra bits, so the resident trial can select repeat
offsets before decoding the literal and match lengths. The
ordinary paged cursor retains its original evaluation order
and per-sequence rollback.
[Measured offset-state baseline](../zstd-source-resident-phases-20261213/README.md)

## Paired diagnostics

Both variants use the same frozen L3/L19 Silesia wires,
resident inputs and retained history and staging workspaces.
The two 24-condition campaigns use CPU 15 with sibling 7
on an i7-10700K. All probes validate plaintext and guards,
and retain the same allocation and callback counts. The
pinned libzstd 1.6.0 uses resident 64 KiB windows. Vort uses
Zig 0.16.0 ReleaseFast and `skylake+pku+sgx`.

An owned native verification group continued on disjoint
physical cores. The driver checks all its thread affinities
at every checkpoint. This qualifies each result as a
diagnostic with background verification. The first campaign
discards zero windows. The second discards two windows above
1% SMT sibling activity.

| Candidate and history | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline and paired 95% interval | Below 0.98x |
| --- | ---: | ---: | ---: | ---: | ---: |
| Short match, linear | 4 | 791.41 | 763.37 | 0.96458x [0.95350, 0.97466] | 2 |
| Short match, wrapped | 20 | 800.19 | 819.62 | 1.02427x [1.02007, 1.02828] | 0 |
| Early offsets, linear | 4 | 782.35 | 751.41 | 0.96045x [0.95180, 0.96765] | 3 |
| Early offsets, wrapped | 20 | 793.52 | 762.47 | 0.96087x [0.95572, 0.96566] | 14 |

The short-match patch's weakest linear row is `ooffice` L19 at
0.93921x. Its wrapped minimum is `dickens` L3 at 0.98202x.
The split changes the emitted linear function even though it
keeps the existing copy algorithm. The early-offset minima
are linear `sao` L19 at 0.93207x and wrapped `dickens` L19 at
0.88876x. Both patches remain experimental under the
throughput and control thresholds.
[Case estimates, callback counts, and provenance](aggregate.json)

Both patches pass 96/96 ReleaseSafe Zstd Source tests. A
short-copy test compares all lengths 3–17 and distances
1–32 with an exact overlap oracle and verifies canaries.
An early-offset test checks the zero-base property of the
format mapping and the predefined literal lookup table.

## Replay

The archive preserves all raw probe reports, isolation checks,
exact candidate builds and patches, and rejected timing windows.
Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-geometry-offset-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

The experimental patches apply to `40e27ce`. Their baseline
is the resident offset-state patch built on `c88eb35`.
