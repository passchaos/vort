# Zstd buffered staging for large Huffman blocks

Trial `a7e2e4b` extends the buffered callback path of
`e6b0291` to four-stream Huffman blocks whose compressed bytes
exceed one reverse-reader page. Staging holds the wire while
the existing entropy pages take the regenerated literals and
reverse sequence bytes. Any stream that straddles both pages
first decodes into the disjoint suffix of staging. After
materialization, the sequence loop can overwrite the wire
with staged plaintext. Failed trials replay the original
source, and a block commits once its final checks succeed.

The six frozen Silesia full-file L3/L19 wires use independent
staging, warmed decoders, one i7-10700K thread, 64 KiB I/O and
no extra history blocks. Zig 0.16.0 ReleaseFast targets
`skylake+pku+sgx`. The pinned comparison is libzstd 1.6.0.
Every row uses four AB and four BA outer pairs and checks
plaintext, guard bytes, progress and workspace capacity.
One row qualifies on CPU 5 and five on CPU 7. The archive
retains all rejected windows.

| Wire | Baseline MiB/s | Trial MiB/s | Trial / baseline | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| `x-ray` L3 | 296.66 | 562.62 | 1.89649x | 72.71% |
| `x-ray` L19 | 240.51 | 293.54 | 1.22052x | 51.53% |
| `sao` L3 | 490.81 | 493.78 | 1.00604x | 58.72% |
| `sao` L19 | 372.61 | 412.90 | 1.10813x | 51.14% |
| `ooffice` L3 | 410.57 | 542.18 | 1.32053x | 61.41% |
| `ooffice` L19 | 382.76 | 392.61 | 1.02575x | 55.45% |

The geometric mean improves from 356.43 to 439.10 MiB/s,
1.23192x [1.22709, 1.23635], and reaches 58.06% of libzstd.
For `x-ray` L3, 64 of 66 blocks exceed the staged reverse
page and account for 98.89% of output. Source read callbacks
drop from 3,868 to 263 per file. Libzstd makes 93 reads on
the same wire. The six rows retain identical workspace
capacity and Vort output callback counts.
[Paired estimates](aggregate.json)

The 132-test Debug Source gate and ReleaseFast probe build
pass. Tests cover bounded short-read retry, insufficient
sequence-page capacity, a corrupt Huffman stream and a
surplus byte before the reverse sequence stream.

## Full-file matrix

All 24 frozen Silesia L3/L19 wires qualify on CPU 10
with the same workspace, callback caps and compressed
bytes. The buffered staged geometric mean rises from
635.42 to 672.65 MiB/s, or 1.05859x [1.05442, 1.06290],
and reaches 59.57% of libzstd. The full `x-ray` L3 and
L19 rows are 1.87763x and 1.25136x versus the baseline,
at 72.32% and 52.42% of libzstd.

`nci` L19 is the only initial point below 0.98x at
0.94171x, with co-timed libzstd at 0.97878x. The
normalized fused sequence loop matches the baseline.
The buffered staged entry has changed register allocation
and branch layout at the same function size. The independent
`nci` L19 estimate is 1.03160x. All 16 initial low rows clear
0.98x after retiming. [Full estimates](full/aggregate.json)
· [Disassembly](full/disassembly.json) · [Cross-lifecycle controls](controls/README.md)

```sh
epoch=docs/performance/decode/zstd-source-staged-dual-page-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay-pilot.sh"
cmp "$copy/pilot-review.json" "$epoch/aggregate.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
