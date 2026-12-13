# Production-base dual-page Huffman controls

These 144 controls compare the `6f5fb21` candidate and
`c501b58` stock probe used for the [full-file target](../README.md).
Each row preserves the exact frozen wire, I/O caps, retained
workspace and decoder lifecycle. The comparator is pinned
libzstd 1.6.0. The probe validates complete decoded bytes,
guards, progress and callback counts.

| Paired control | Rows | Candidate / baseline, paired 95% interval | Initially below 0.98x | Below on retime |
| --- | ---: | ---: | ---: | ---: |
| Ordinary input, arena history | 24 | 1.00931x [1.00575, 1.01273] | 0 | 0 |
| Resident input, history output | 24 | 1.00951x [1.00490, 1.01451] | 2 | 0 |
| Buffered input, staged output | 24 | 1.01190x [1.00511, 1.01822] | 4 | 0 |
| Ordinary input, staged full file | 24 | 1.00293x [0.99909, 1.00668] | 2 | 0 |
| Ordinary staged 64 KiB and 1 MiB prefixes | 48 | 1.00318x [1.00145, 1.00492] | 3 | 0 |

The 11 initially low controls and both low buffered-history
target rows receive four AB and four BA outer pairs on
independent physical cores. Every retimed point estimate
clears 0.98x. The lowest is buffered staged `x-ray` L3
at 0.98506x [0.97695, 0.99364], with co-timed libzstd
at 0.98244x. Its interval crosses the floor.

The buffered-history target retimes measure `dickens` L3
at 0.99853x [0.99325, 1.00397] and `samba` L3 at
1.01313x [1.00890, 1.01719]. The 24-wire target group
retains its initial 3.37% geometric-mean gain over stock.
The archive preserves the original low measurements and
the separate confirmed measurements. [Complete controls and retimes](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-dual-page-main-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
