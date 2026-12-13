# Controls for bounded fused history matches

These 144 controls use the same `7699110` and `1160229`
probes as the [history measurements](../README.md).
The pinned comparator is libzstd 1.6.0. Each row uses the
same frozen compressed bytes and decoder lifecycle, 64 KiB
I/O, one i7-10700K thread, and warmed workspaces. The
timed children verify full output, progress and retained
workspace sizes.

| Control lifecycle | Rows | Candidate / baseline, paired 95% interval | Initially below 0.98x | Below after first retime |
| --- | ---: | ---: | ---: | ---: |
| Ordinary arena history | 24 | 1.00620x [1.00158, 1.01094] | 4 | 0 |
| Buffered staged output | 24 | 0.99481x [0.98924, 0.99996] | 5 | 0 |
| Ordinary compact history | 24 | 1.00719x [1.00245, 1.01210] | 2 | 0 |
| Ordinary staged full file | 24 | 0.98722x [0.98267, 0.99153] | 8 | 2 |
| Ordinary staged 64 KiB and 1 MiB prefixes | 48 | 0.99813x [0.99671, 0.99954] | 6 | 2 |

All 25 initially low rows receive four AB and four BA
outer pairs on an independent physical core. The first
retime leaves four ordinary staged rows below the
0.98x point-estimate floor.

| Retimed wire | Candidate / baseline, paired 95% interval | Co-timed libzstd |
| --- | ---: | ---: |
| `dickens` full L19 | 0.97651x [0.95748, 0.99321] | 0.98006x |
| `nci` full L19 | 0.96948x [0.96088, 0.97964] | 0.98211x |
| `nci` 64 KiB L19 | 0.97454x [0.96704, 0.98119] | 0.99464x |
| `xml` 64 KiB L19 | 0.96867x [0.96082, 0.97609] | 0.99134x |

The exact ELF comparison checks the staged compressed
executor, the three whole-page sequence instantiations,
and the native Huffman literal reservoir. Each retains
its size and instruction stream after normalizing
direct relocations and anonymous symbol suffixes.
Their linked addresses move by -16 to +240 bytes.
The four low timings still require an explanation.
[ELF evidence](default-elf-comparison.json) · [Raw intervals](aggregate.json)

The archive retains rejected windows and zero-row
attempts. A second independent repeat of the four low
rows is queued. The production-base combination uses
its own performance and release controls.

```sh
epoch=docs/performance/decode/zstd-source-fused-bounded-match-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
