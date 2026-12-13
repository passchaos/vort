# Zstd Source resident compressed blocks

This pilot gives the staged Source decoder explicit access to an immutable,
complete compressed block. It shares Vort's four-stream Huffman kernel,
decodes the literals into the existing caller page, and reads FSE
sequences directly from the compressed span. The existing fused loop
still performs the copies and publishes the block. If the trial fails,
the paged executor supplies the final result and error order.

## Paired results

The baseline is the measured `7599828` executable. Every condition uses
the same frozen Silesia L3/L19 compressed bytes in the baseline and
candidate. Each row uses warmed retained contexts, one logical CPU,
64 KiB read and write caps, equal history and page capacities, and
guarded byte-exact validation. Ratios are throughput ratios. Intervals
are paired 95% intervals conditional on the fixed rows and samples.
[Production baseline](../zstd-source-staged-production-20261213/README.md)

| Source lane | Plaintext | Rows | Baseline MiB/s | Candidate MiB/s | Ratio and paired 95% interval |
| --- | --- | ---: | ---: | ---: | ---: |
| Explicitly resident | Full file | 24 | 467.13 | 525.81 | 1.12562x [1.12131, 1.13026] |
| Explicitly resident | 1 MiB | 24 | 495.77 | 564.13 | 1.13789x [1.13535, 1.14023] |
| Explicitly resident | 64 KiB | 24 | 456.73 | 578.10 | 1.26572x [1.26344, 1.26787] |
| Ordinary callback | Full file | 24 | 466.73 | 466.44 | 0.99940x [0.99446, 1.00394] |
| Ordinary callback | 1 MiB | 24 | 492.77 | 493.37 | 1.00121x [0.99901, 1.00350] |
| Ordinary callback | 64 KiB | 24 | 456.09 | 458.28 | 1.00481x [1.00274, 1.00682] |

The resident matrix improves **17.47%** geomean, with a 4.46% gain on
the weakest row, `dickens` 1 MiB L19. For the 24 full files, physical
read callback bytes fall from 119,048,661 to 7,216,691, while read calls
fall from 392,054 to 362,395. All output calls and bytes match. The
candidate widens the public Source value. Its reported retained
Source-to-sink decoder state rises from 19,136 to 19,312 bytes.

Six ordinary callback conditions are below 0.98x. Full-file `xml` L3 is
lowest at 0.95066x. The first independent repeat restores `ooffice`
1 MiB L3 to 1.00384x. Its second batch, for `nci` 64 KiB L3, uses all
eight allowed attempts without an eligible SMT window. The four
remaining rows in that repeat have no samples. This evidence package
keeps the candidate as an experiment. [Measurements](aggregate.json)

Zig 0.16.0 ReleaseFast targets `x86_64-linux-gnu`, `skylake+pku+sgx`,
on an i7-10700K. The resident and callback experiments have 17 and
3 rejected attempts on CPUs 3 and 12. The repeat uses CPU 5. Each
batch admits the first complete window with sibling busy time at most
1%. The original probe measures libzstd 1.6.0 with copy-fed streaming
input in both outer roles. A same-residency comparison requires a
direct input view on the libzstd side. [libzstd input admission](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2272-L2316)

## Validation and replay

The exact-capacity test uses four streams, detects a one-byte shortage,
checks canaries, retries a metadata input fault and a partial sink
write, and verifies the precedence of an earlier sequence read fault
over a later malformed Huffman stream. The candidate passes 14/14
targeted ReleaseSafe tests and 522/522 Source reverse-reader and
history workspace tests across native, i386 and WASI.
The ReleaseSafe Source-to-sink differential against the pinned libzstd
also completes all 11 build steps on the ordinary callback path.

Run from a Vort checkout containing the archived driver dependencies.

```sh
epoch=docs/performance/decode/zstd-source-resident-block-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/replay.py" | cmp - "$copy/replay.log"
python3 "$copy/combine.py" | cmp - "$epoch/aggregate.json"
```
