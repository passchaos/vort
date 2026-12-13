# Zstd Source post-offset phase samples and exact short matches

The in-place repeat-offset build is the current resident performance
reference. This study samples its exact measured ReleaseFast binary
and the exact raw-split baseline on the same Silesia `sao` inputs.
Both Vort builds and the pinned libzstd receive resident input.
[In-place offset measurement](../zstd-source-resident-phases-20261213/README.md)

## Phase samples

The captures use `perf` at 2,999 Hz with `cycles:u` and Intel
LBR. Offline attribution uses the actual sample PC and its
inline source location. Shared memcpy calls also use the LBR
return locations. Each child runs four paired batches with
24 decodes per side in each batch and compares complete
output and guards. The pinned wire and binary SHA-256 values
are preserved with the capture command and raw probe report.

| Case and capture pair | Sequence periods, raw split → offsets | Match periods, raw split → offsets |
| --- | ---: | ---: |
| Linear `sao` L19, CPU 15 and sibling 7 | 4.057B → 2.221B | 2.845B → 2.291B |
| Linear `sao` L19, CPU 5 and sibling 13 | 3.958B → 2.225B | 2.061B → 2.171B |
| Wrapped `sao` L3, CPU 5 and sibling 13 | 2.476B → 1.501B | 0.868B → 0.836B |

On the two matched linear profiles, the candidate attributes
19.41–20.12% of the complete process's sampled periods to sequence
decode and 19.63–20.02% to match copy. Both shares use the
same denominator, which includes both implementations and
the benchmark harness. In the independent candidate capture,
the 32-bit store at `0x1363ad5` accounts for 64.31% of linear
match memcpy periods and 45.12% of wrapped match memcpy periods.
It is in compiler-rt's 4–15 byte dispatch. This narrows the
copy experiment to the observed range.

Three initial runs exceed 1% SMT sibling activity and stay in
the archive with their rejected status. The replacement capture
completes both pairs on another physical core. The active owned
native gate runs on a disjoint CPU set comprising 1, 4, 6, 9,
12, and 14. The prior ReleaseSafe build group is suspended while
sampling and resumed afterward.
[Phase periods, validity, and exact hot PC](aggregate.json)

## Exact copy experiment

The fused history loop specializes non-overlapping matches
of length 4–15 with the existing exact 4–7 and 8–15 byte copy
helpers. It keeps the existing copier for other lengths and
overlap and the checked previous-run path across a history
boundary. It writes within the current match's exact span.

The ReleaseSafe Source suite passes 96/96 tests. The new test
checks lengths 3–17 and distances 1–32 against a byte-at-a-time
oracle, including the overlap cases and surrounding canaries.

## Diagnostic timing

The 24-condition comparison uses the exact in-place offset
baseline and the new copy build. Both Vort probes receive the
same immutable backing. The resident libzstd reference uses
64 KiB windows. The driver verifies full bytes, guard regions,
retained capacities, and callback counts on each child.

| History geometry | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Linear | 4 | 698.96 | 682.43 | 0.97636x [0.95815, 0.99403] |
| Wrapped | 20 | 717.87 | 741.43 | 1.03283x [1.02594, 1.03933] |

The first command's eight untimed windows reject a sleeping
supervisory shell as competing work. The retry verifies that
shell's blocked wait and validates every thread of the owned
background gate against its disjoint allowed CPU set. The final
diagnostic uses CPU 11 with sibling 3 and discards two windows
above 1% sibling activity. The background gate remains active at
all 32 qualified checkpoints. These results describe diagnostic
performance with a disjoint background gate.

Linear `ooffice` and `reymont` L19 and wrapped `webster` L3
fall below 0.98x. The weakest linear row is `reymont` L19 at
0.91312x. The two geometries respond differently to this complete
binary. The exact-copy variant remains experimental; the
in-place offsets build remains selected for release validation.
[Exact diagnostic rows and measurement conditions](aggregate.json)

## Replay

The archive preserves actual sampled PCs and periods, LBR call
chains, inline source maps, benchmark source and build receipts,
and all diagnostic windows. Run from the Vort checkout root.

```sh
vort_epoch=docs/performance/decode/zstd-source-match-range-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

The copy patch applies to `2ef5082`. The measured in-place
offset baseline was built at `c88eb35`. Live capture uses the
pinned probe paths and the Linux PMU configuration in the
recorded commands.
