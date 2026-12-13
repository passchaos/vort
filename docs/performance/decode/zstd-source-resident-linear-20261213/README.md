# Zstd Source resident decode with linear history

The frame-dispatch candidate originally fuses resident decoding
only when a frame uses a wrapped output arena. This experiment
extends the same block executor to frames with a pledged size that
fits in the retained linear history. The executor validates the
exact output reservation against the committed prefix before
borrowing input. It publishes the linear history head only after
sequence decoding and size validation succeed. The existing
linear executor handles rejects and blocks outside the fast path.
[Frame-dispatch baseline](../zstd-source-dispatch-layout-20261213/README.md)

Both builds retain the same decoded history and staging allocations.
The candidate can borrow the existing staging page for a literal
section that exceeds the literal page. The fused state, checksum,
and output publication rules apply to both history geometries.

## Measured throughput

Both Vort probes receive the same full immutable backing. The
pinned libzstd probe receives resident 64 KiB windows, with zero
read callbacks. The probes compare complete plaintext and guards
on every timed batch. Each sample uses the same frozen Silesia
wire, retained workspaces, 64 KiB sink limits, and alternating
process and implementation orders.

| History geometry | Conditions | Dispatch baseline MiB/s | Linear candidate MiB/s | Candidate / baseline and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Linear | 4 | 512.55 | 586.66 | 1.14460x [1.13980, 1.14904] |
| Wrapped | 20 | 606.62 | 608.80 | 1.00360x [0.99870, 1.00874] |

The linear conditions are full-file L19 frames. All four improve.

| Input | Throughput ratio | Paired 95% interval | Vort read calls |
| --- | ---: | ---: | ---: |
| `ooffice` | 1.21765x | [1.20994, 1.22547] | 6,014 → 587 |
| `reymont` | 1.08599x | [1.07735, 1.09485] | 2,712 → 372 |
| `sao` | 1.17687x | [1.16221, 1.18922] | 6,079 → 2,217 |
| `xml` | 1.10292x | [1.09687, 1.10852] | 3,893 → 576 |

Read calls across the linear cohort fall from 18,698 to 3,752,
and callback bytes read fall from 9,397,958 to 2,353,194.
The recorded write counts, written bytes, and retained workspaces
match. The linear candidate reaches 49.67% of libzstd on these
four conditions. The wrapped controls keep identical callback
totals.
[Per-row timings, callbacks and workspace bytes](aggregate.json)

The host is an i7-10700K, and Vort uses Zig 0.16.0 ReleaseFast
for `x86_64-linux-gnu` with `skylake+pku+sgx`. The initial
matrix runs single-threaded on CPU 6 with SMT sibling 14.
It retains one discarded isolation window.
The libzstd 1.6.0 pin is
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, compiled with GCC
11.4.0 and `-O3 -DNDEBUG -march=skylake`. Qualification caps
sibling activity at 1%. The owned full-gate process group was
suspended for the timed windows and resumed on exit.

## Independent repeats

CPU 2 with SMT sibling 10 repeats the `ooffice` target and both
wrapped controls initially below 0.98x. Each row uses four AB and
four BA process pairs. All three windows qualified on the first
attempt.

| Condition | First comparison | Repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| Linear `ooffice` L19 | 1.21765x | 1.20875x | [1.19491, 1.22274] |
| Wrapped `dickens` L3 | 0.97070x | 1.00963x | [1.00486, 1.01453] |
| Wrapped `webster` L19 | 0.96626x | 1.01321x | [0.98878, 1.03908] |

The wrapped controls both reach 0.98x on repeat. The linear
extension remains experimental pending ordinary callback and
full repository qualification on top of the dispatch candidate.
[Independent results by process order](aggregate.json)

## Remaining block coverage

The prior [wire census](../zstd-source-fused-wrap-20261213/README.md)
and frame headers read from the exact frozen probes distinguish
the geometry and format admission conditions. In `sao` L19,
39 compressed blocks use raw literals and otherwise have a full
output reservation and sequences. They represent 3,211,855
decoded bytes, 44.3% of the file. Five more blocks lack a full
reservation and account for 109,275 bytes. The four-Huffman-stream
gate admits the format and geometry of the remaining 75 blocks.
These layout counts identify raw literal sections as the largest
coverage opportunity in this condition.
[Block counts and decoded bytes](aggregate.json)

## Correctness checks

The ReleaseSafe suite passes 16/16 focused tests. The same
checksummed fixture now exercises both history geometries.
The linear case uses exactly the advertised window, rejects
literal-range callbacks, and checks sink retry, staging reuse
with a short literal page, and exact decoded output. A malformed
Huffman marker combined with an earlier ordinary source fault
also exercises error precedence and output publication.

The same measured source passes the native, i386, and WASI
Source gates across 16/16 build steps and 246/246 tests.
The archive binds the terminal log to the candidate's source and
patch digests.

## Replay

The archive includes both source patches and binary identities,
the measured build records, the complete process reports and
discarded windows, and the qualified repeats. Run from the root
of a Vort checkout with the checked-in benchmark helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-linear-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

The linear source patch applies at `6bfbbae`. The measured
dispatch baseline was built at `ccbb2c2`.
