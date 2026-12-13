# Zstd Source compact history on the integrated decoder

The paired build adds the two-span output history to a baseline that
already contains whole sequence pages, bounded history moves and
oversized buffered Huffman decoding. The baseline is `cc7d89a` and
the candidate is `8adb268`. Both retain the same caller history,
staging and 64 KiB entropy pages. The candidate adds 72 bytes to
the decoder object and 12,467 bytes of defined Zstd text (+4.80%).

The primary lifecycle uses ordinary Source callbacks, history as output,
zero extra history blocks and 64 KiB I/O limits. It decodes the same
24 frozen full-file Silesia L3/L19 wires with warmed workspaces on one
i7-10700K thread. Vort uses Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. The matched reference is libzstd 1.6.0 using
`ZSTD_decompressStream` with a retained context.

| Qualified matrix | Wires | Baseline MiB/s | Candidate MiB/s | Candidate / baseline, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Initial, logical CPUs 6 and 7 | 24 | 643.85 | 675.71 | 1.04949x [1.04457, 1.05445] | 60.24% |
| Independent, logical CPUs 13, 3 and 10 | 24 | 649.95 | 681.03 | 1.04782x [1.04156, 1.05419] | 59.76% |

The paired intervals condition on the fixed corpus and captured
processes. Each matrix retains only windows with at most 1% SMT
sibling activity and resumes outstanding rows on a different physical
core. Rejected windows remain in the archive. The initial `nci` L19
and `sao` L19 ratios are 0.90399x and 0.96650x, with co-timed
reference ratios of 0.83599x and 0.94861x. In the independent matrix
those rows reach 1.00346x and 1.02697x.

Both complete matrices verify exact output, callback byte counts and
progress. Vort read counts and bytes match between the two builds.
Each matrix adds 78 sink calls at the history seams.
[Full row estimates](aggregate.json)

## Where the ordinary Source path spends work

The compact executor uses a paged literal cursor on ordinary callbacks.
Forward FSE metadata deliberately reads one logical byte at a time to
avoid touching the reverse payload before the metadata validates. The
mode byte and table description lengths from the three frozen streams
below account for an estimated 76–82% of Vort's measured read calls.
This is a count of callbacks. Their share of CPU time has to be sampled
separately. [FSE callback count](slow-l3-metadata-reads.json)

| Full-file L3 wire | Candidate / libzstd, initial matrix | All Vort / libzstd read calls | FSE metadata reads estimated from wire |
| --- | ---: | ---: | ---: |
| `sao` | 43.34% | 16,276 / 85 | 12,295 |
| `ooffice` | 45.42% | 7,248 / 48 | 5,925 |
| `x-ray` | 48.21% | 3,980 / 93 | 3,119 |

In an earlier diagnostic build, making the whole block available to
`x-ray` reduced calls from 3,980 to 199 while cycles per output byte
moved from 12.49 to 12.00. Scratch overlap still sent 53 of the 66
blocks to the paged executor. With resident input on both sides and
Vort history output, the four hardware-counter cases still took
1.31–1.82 times the reference cycles. Improving complete-block
admission and reducing work in the admitted kernel are distinct
targets. [Earlier input and output factors](../zstd-source-input-output-factors-20261214/README.md)

## Validation and replay

The integrated candidate passes 106 Debug Source tests. ReleaseSafe
portability passes 17/17 steps, including 270 native and i386 tests
and the WASI runner. The pinned Source/sink differential passes
11/11 steps. The [168 controls and independent retimes](controls/README.md)
find two `webster` 64 KiB rows below 0.98x. The whole-repository
release gate remains outstanding.

```sh
epoch=docs/performance/decode/zstd-source-integrated-compact-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
cmp "$copy/slow-l3-metadata-reads.json" "$epoch/slow-l3-metadata-reads.json"
```
