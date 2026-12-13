# Zstd Source resident sequence and match experiments

Both kernel experiments start from the resident wrapped-history executor
with the larger literal workspace. The sequence variant caches the
eight-byte input word across neighboring FSE groups. It reloads if the
next group falls outside that word. Groups wider than 56 bits and the
physical reverse-stream tail retain the checked reader. The match
variant selects exact first and last fixed-width stores for contiguous,
non-overlapping matches of 3–31 bytes. The existing kernel handles
overlap, longer matches, and the previous run. The two variants were
built and measured independently.
[Resident capacity baseline](../zstd-source-capacity-copy-20261213/README.md)

## Matched kernel comparison

Each variant uses the 20 frozen full-file Silesia L3/L19 conditions
admitted to the wrapped-history lane. The baseline and candidate both
get full immutable Vort input. The libzstd side receives direct 64 KiB
input windows. Both use the same retained workspace sizes and 64 KiB
sink limit as their matched baseline. Independent processes alternate
AB and BA order, and each process alternates its Vort and libzstd
calls over two warmup and six measured pairs.

Each actual decoded buffer is compared byte for byte with the original
fixture after every measured batch. The raw ledger binds compressed
sizes, wire hashes, executable identities, exact commands, workspace
bytes, and isolated child RSS. The archive keeps every discarded
isolation window as well as the qualified rows.

The host is an Intel Core i7-10700K. Vort uses Zig 0.16.0 ReleaseFast
on `x86_64-linux-gnu` with `skylake+pku+sgx`. The pinned libzstd
1.6.0 revision is `01b7154f1172432f8abe9b3bb9909e14a1176b7d`,
built with GCC 11.4.0 and `-O3 -DNDEBUG -march=skylake`. All
decoder runs are single-threaded, and qualification caps SMT sibling
activity at 1%.

| Variant | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline (paired 95% interval) | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cached input word | 607.62 | 580.74 | 1,134.60 | 0.95575x [0.95183, 0.95986] | 51.18% |
| Exact short matches | 605.29 | 589.55 | 1,146.86 | 0.973995x [0.96882, 0.97902] | 51.41% |

These throughput values are geometric means over 20 conditions.
The libzstd values come from the candidate processes. The word cache
used CPU 14 and sibling 6. The match run used CPU 13 and sibling 5.
Each rejected two isolation windows.

| Case | Cached word / baseline | Exact short match / baseline |
| --- | ---: | ---: |
| `x-ray` full L3 | 0.97322x [0.96613, 0.97942] | 1.01964x [1.00384, 1.03874] |
| `nci` full L19 | 0.94455x [0.91261, 0.99872] | 0.97932x [0.95224, 1.00958] |

The cache falls below 0.98x on 18 rows, with `xml` L3 worst at
0.91953x. The match variant falls below 0.98x on eleven rows, with
`dickens` L3 worst at 0.92175x. Both variants stay out of the
resident capacity candidate. The compiled fused executor grows
from 4,269 bytes to 4,445 bytes with the cache and 4,689 bytes
with exact short matches. These are static symbol sizes.
[Per-row measurements](aggregate.json)

## Capacity path against production

The capacity build from the previous experiment was also measured
directly against the production Source build. The benchmark source
at `2d202c9` matches the decoder and probe sources at `f73eda4`.
The equivalent production probe was built at `f44d8d8`.
CPU 10 and sibling 2 qualified all eight batches, with two
discarded windows.

| Comparison on full files | Rows | Production MiB/s | Capacity MiB/s | Paired ratio and 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Wrapped output, resident candidate | 20 | 517.42 | 606.61 | 1.17237x [1.16513, 1.17928] |
| Ordinary callbacks, linear and wrapped | 24 | 518.06 | 512.88 | 0.99001x [0.98467, 0.99517] |

Both sides retain the same workspace and callback caps. In the
first row the candidate opts into the immutable-byte interface
and the production probe uses the ordinary callback. This
measures the combined admission and execution change. The
libzstd adapter uses ordinary memory-backed pages on both
sides of this production campaign. All twenty wrapped
conditions improve, from `nci` L3 at 1.02608x to `x-ray`
L3 at 1.53527x.

The ordinary control uses callbacks on both sides and includes
twenty wrapped and four linear-history conditions. Five ordinary rows
initially fall below 0.98x. Their callback counts and workspace bytes
match. The first `xml` L3 estimate is 0.88632x, with AB and BA
subsets of 0.81185x and 0.96762x.
[Production and control estimates](aggregate.json)

The five rows were rerun on CPU 1 with sibling 9. Each row uses
four AB and four BA outer trials. All windows qualified on their
first attempt.

| Ordinary control | Initial | Repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| `mozilla` L3 | 0.97098x | 0.99041x | [0.98230, 0.99715] |
| `nci` L3 | 0.95471x | 0.99296x | [0.98667, 0.99954] |
| `ooffice` L19 | 0.96772x | 0.99012x | [0.98201, 0.99771] |
| `xml` L3 | 0.88632x | 0.98930x | [0.98245, 0.99600] |
| `x-ray` L19 | 0.96410x | 0.98464x | [0.97370, 0.99458] |

The last row's AB subset is 0.96510x, and its BA subset is
1.00458x. The three ordinary compressed executor symbols keep
their byte sizes and static instruction counts. Their linked
addresses move by 0x3ad0. These observations leave the precise
cause of the timing differences open.
[Per-order estimates and ELF symbol measurements](aggregate.json)

## Default callback controls

The same production and capacity executables were compared on
all 72 default Source controls, without enabling history-backed
output or immutable input. CPU 13 and sibling 5 qualify the
twelve batches after one discarded isolation window.

| Default lane | Rows | Candidate / production | Paired 95% interval | Below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24 | 1.00226x | [0.99679, 1.00749] | 3 |
| 1 MiB | 24 | 1.00675x | [1.00423, 1.00922] | 1 |
| 64 KiB | 24 | 1.00182x | [0.99886, 1.00479] | 0 |

Both executables report identical callback totals and workspace
sizes on these controls. The lowest initial full-file ratio is
`x-ray` L19 at 0.93408x.

The four low estimates were repeated on CPU 10 with sibling 2,
using four AB and four BA trials per condition. All four windows
qualify on their first attempt.

| Default control | Initial | Repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| `x-ray` 1 MiB L3 | 0.97969x | 0.99281x | [0.98777, 0.99765] |
| `ooffice` full L3 | 0.96876x | 0.99984x | [0.99383, 1.00567] |
| `osdb` full L19 | 0.95266x | 0.99052x | [0.96839, 1.01417] |
| `x-ray` full L19 | 0.93408x | 0.99837x | [0.98971, 1.00634] |

## Independent confirmation and disposition

CPU 6 and sibling 14 repeat the two controls whose independent
intervals cross 0.98x. Each uses four AB and four BA trials. Both
windows qualify on the first attempt.

| Control | Confirmation | Paired 95% interval | AB | BA |
| --- | ---: | ---: | ---: | ---: |
| Ordinary callback, wrapped `x-ray` L19 | 0.97988x | [0.96924, 0.98893] | 0.99661x | 0.96342x |
| Default callback, `osdb` L19 | 0.99614x | [0.97673, 1.01435] | 0.97949x | 1.01308x |

The capacity build remains experimental. Its eligible route
improves 17.24% over production, with all twenty target conditions
above parity. The latest `x-ray` L19 point estimate on the ordinary
wrapped path falls just below 0.98x. The default version of that
row repeats at 0.99837x. This preserves a concrete ordinary
wrapped-path case for isolating the resident dispatch and linked
code placement before running the full production gate.
[Exact confirmation data](aggregate.json)

## Correctness checks

Both measured variants pass 16/16 focused ReleaseSafe tests. The
resident tests also exercise literal workspace reuse and a late
failed trial with a preserved sink prefix. The cached-reader test
checks exact output bits against the checked reader across all
eight markers, including refills and over-width fallback. The
match test compares 4,416 distance and length combinations with
forward byte-at-a-time LZ copying, including overlap and the bytes
surrounding the destination.

The production comparison uses the capacity build whose boundary
and Source portability checks are recorded with the prior capacity
experiment. This round exercises the timed inputs and the two
new kernels. A production candidate still requires the full
repository verification.
[Capacity validation](../zstd-source-capacity-copy-20261213/README.md#validation)

## Replay

The archive contains the exact kernel patches, the measured capacity
baseline patch, the equivalent production build records, raw timing
and isolation ledgers, and the targeted test logs. Replay recomputes
the qualified results and checks the ordinary callback totals. Run
it from the root of a Vort checkout with the checked-in benchmark
helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-sequence-match-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

Apply the `reservoir/candidate-source.patch` or
`match/candidate-source.patch` to `2d202c9` to rebuild those probes.
The archive binds the capacity probe to its build at `f869f9a`. The
run scripts and manifests record the live commands and pinned
Silesia inputs.
