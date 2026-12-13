# Zstd Source resident raw literals

The linear-history experiment accepts compressed blocks with four
Huffman streams. This follow-up also admits compressed blocks whose
literal section already contains raw bytes. It borrows the checked
literal payload directly from immutable input and feeds the existing
resident sequence executor. It retains the previous Huffman table
across raw blocks and uses the ordinary executor if a trial fails.
[Linear-history baseline and block census](../zstd-source-resident-linear-20261213/README.md)

## Initial comparison

Both Vort probes receive resident input and retain the same workspace
sizes. The reference libzstd receives resident 64 KiB windows. All
probes compare decoded bytes and guards after every measured batch
using the same frozen Silesia wires. The initial matrix ran on CPU 1
with SMT sibling 9. Eight isolation windows exceeded the 1% sibling
activity limit and were discarded.

| History geometry | Rows | Baseline MiB/s | Raw candidate MiB/s | Candidate / baseline and paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Linear | 4 | 579.38 | 599.02 | 1.03389x [1.02795, 1.03974] |
| Wrapped | 20 | 606.20 | 608.98 | 1.00459x [1.00076, 1.00861] |

The primary `sao` L19 linear condition increases from 367.93 to
424.19 MiB/s, up 15.29%. Read calls drop from 2,217 to 372 and
read bytes from 2,246,944 to 81,520. Across the four linear files,
read calls drop from 3,752 to 1,725. The candidate reaches 51.29%
of the resident libzstd reference over the linear cohort.
[Exact callbacks and timing results](aggregate.json)

## Independent comparison

CPU 2 and sibling 10 repeat the linear `sao` target and the two
wrapped controls initially below 0.98x, with four AB and four BA
trials per row. Every window qualified on its first attempt.

| Condition | Initial ratio | Repeat ratio | Repeat paired 95% interval |
| --- | ---: | ---: | ---: |
| Linear `sao` L19 | 1.15291x | 1.11549x | [1.09945, 1.13168] |
| Wrapped `sao` L3 | 0.95094x | 0.94089x | [0.93320, 0.94921] |
| Wrapped `x-ray` L3 | 0.96921x | 0.97887x | [0.97284, 0.98506] |

The wrapped regressions persist with equal callback counts, read
bytes, write bytes, and workspace sizes. The shared resident
sequence executor stays at 4,269 bytes in both builds and moves
48 bytes. The fused frame method grows from 1,977 to 2,319 bytes.
These observations measure complete binaries and leave the exact
cause of the wrapped regressions open.

## Separate raw block function

The follow-up compiles the raw and Huffman admission paths separately.
The raw entry uses its own executable section while both paths share
the resident sequence executor. On CPU 4 with sibling 12, the focused
screen retains a 1.12297x gain for linear `sao` L19. Wrapped `sao` L3
and `x-ray` L3 reach 1.00516x and 1.00410x.

The 24-condition comparison on CPU 6 with sibling 14 gives a linear
geomean of 1.02601x [1.02297, 1.02905] and a wrapped geomean of
1.00299x [0.99862, 1.00753]. It discards zero isolation windows.
The `sao` L19 target improves 10.36%. The previous wrapped controls
reach point estimates of 1.01283x and 0.99316x. The `x-ray` L3
interval [0.97657, 1.00768] crosses 0.98x. Three other wrapped rows fall below
0.98x, led by `mr` L19 at 0.94636x. The linear cohort reaches
51.02% of libzstd in this run.

Every callback signature matches the first implementation on the
same condition. The split resident frame method is 2,247 bytes,
and the separately placed raw block entry is 1,742 bytes. The
shared sequence executor remains 4,269 bytes and has a different
link address in each binary. Both raw implementations remain
experimental under the throughput and control gates. The split
closes the two original control regressions in the measured
builds, with a 2.60% linear geomean and additional control lows.
[Complete split screen, matrix, and ELF evidence](aggregate.json)

## Correctness and host

Both raw candidates pass 17/17 focused ReleaseSafe tests. The
libzstd-generated raw-literal witness uses non-RLE sequence tables
and checks both linear and wrapped histories. Plain callbacks reject
reads over literals or sequences. The resident decoder delivers
the complete plaintext through sink backpressure, keeps the
literal page and staging untouched, and preserves both history
canaries.

Vort uses Zig 0.16.0 ReleaseFast on `x86_64-linux-gnu` with
`skylake+pku+sgx`. The single-thread measurements run on an
i7-10700K. The resident libzstd 1.6.0 reference uses
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC
11.4.0 and `-O3 -DNDEBUG -march=skylake`. The owned full-gate
process group was suspended for the timed windows and resumed on
exit.

## Replay

The archive contains the original raw and split patches, prior
linear build receipt, complete qualified and rejected timing
windows, compiler logs, and ELF symbol evidence. Run from the
root of a Vort checkout with the checked-in benchmark helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-resident-raw-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

Both raw patches apply at `1e1faea`. The linear baseline was
built at `6bfbbae`.
