# Zstd buffered history output with large Huffman blocks

The buffered-history executor collects a compressed block in staging.
When the decoded Huffman literals exceeded one page, the fused path
requested that same staging buffer for literals and the alias check
sent the block to the paged executor. Candidate `1160229` decodes
eligible four-stream literals into the two existing entropy pages.
It borrows the reverse sequence bytes from the collected block and
writes output to the history reservation. A rejected trial replays
the checked path over the retained wire.

The baseline is the integrated `8adb268` build. The matched lifecycle
uses `BlockReadByteSource`, history output with two extra block slots,
64 KiB I/O caps and warmed contexts. The pinned reference is libzstd
1.6.0 with `ZSTD_decompressStream`. Both builds use Zig 0.16.0
ReleaseFast for `skylake+pku+sgx` on one i7-10700K thread per run.
Each side uses the same frozen Silesia compressed bytes and checks
all decoded bytes, guards and progress. Workspaces and decoder
object sizes match. Defined Zstd text grows from 272,057 to
276,786 bytes (+1.74%).

| Matched group | Baseline MiB/s | Candidate MiB/s | Candidate / baseline, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Six full-file slow cases, CPU 6 | 486.77 | 533.52 | 1.09605x [1.09278, 1.09933] | 70.03% |
| `x-ray` full L3, CPU 6 | 377.39 | 637.95 | 1.69042x [1.67916, 1.70178] | 83.39% |
| Full-file L3/L19 matrix, 24 cases, CPUs 11 and 12 | 798.71 | 817.73 | 1.02382x [1.01865, 1.02849] | 71.28% |
| `x-ray` full L3, CPU 12 | 376.80 | 651.17 | 1.72814x [1.70749, 1.75029] | 83.09% |

The conditional intervals resample within the captured paired strata.
The focused CPU 6 runs use four AB and four BA outer pairs for each
case. The full matrix uses one AB and one BA outer pair per wire.
Three batch windows above the 1% SMT-sibling activity limit leave
18 qualified full-matrix rows on CPU 11. The six outstanding rows
complete on CPU 12. The raw archive also retains a rejected pilot
window. [All matched rows](aggregate.json)

The CPU 6 L3 `sao` and `ooffice` ratios are 1.02812x and 0.99405x.
Counting execution and successful frame-position writes in the exact
candidate binary finds 53 split-kernel commits per `x-ray` L3 decode,
two for `sao` L3, and zero for `ooffice` L3. The counters use
debugger breakpoints outside the timing windows. `x-ray` L3 retains
199 Vort and 93 libzstd read calls. [Kernel admission and commit counts](fused-counts.json)

The independent full matrix confirms the `x-ray` cliff repair and
its geometric-mean gain is 2.38%. The initial `dickens` L19,
`webster` L19 and `xml` L3 full-matrix estimates fall below
0.98x at 0.96869x, 0.97762x and 0.95751x. Their co-timed
reference ratios are 0.96146x, 1.03318x and 0.96120x.
All three independently retimed rows clear the 0.98x floor.
The retry uses four AB and four BA pairs per wire on CPU 9 against
the same compressed bytes, workspace sizes and reference build.
The [168 cross-lifecycle controls](controls/README.md) also clear
the point-estimate floor after retiming. The whole-repository
release gate remains outstanding. [Independent repeats](retime/aggregate.json)

| Retimed full-file wire | Candidate / baseline, paired 95% interval | Co-timed reference |
| --- | ---: | ---: |
| `dickens` L19 | 1.00987x [0.99621, 1.02369] | 1.01136x |
| `webster` L19 | 1.04572x [1.01905, 1.07464] | 1.02412x |
| `xml` L3 | 0.99334x [0.99077, 0.99609] | 0.99654x |

[Matched hardware profiles](profile/README.md) trace the reduced
Huffman work and the remaining fused-copy and sequence work.

## Validation and replay

The candidate passes 136 native Debug Source tests. The
ReleaseSafe native, i386 and WASI Source gate passes 17/17
steps with 272 native and i386 tests. The fixed-reference
Source/sink differential passes 11/11 steps. Test scenarios
include exact page capacity, one byte short, input-read retry,
output short-write retry, and corruption before publication in
both linear and wrapping history. ReleaseFast smoke checks
verify all bytes of the three full-file L3 inputs.

```sh
epoch=docs/performance/decode/zstd-source-buffered-history-huffman-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
cmp "$copy/fused-counts.json" "$epoch/fused-counts.json"
retime=$(mktemp -d)
tar -xJf "$epoch/retime/raw.tar.xz" -C "$retime"
bash "$retime/replay.sh"
cmp "$retime/aggregate.json" "$epoch/retime/aggregate.json"
```
