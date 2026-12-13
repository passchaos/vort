# Zstd dual-page Huffman control matrix

These 168 rows compare the same `1160229` dual-page
Huffman candidate and `8adb268` integrated baseline as the
[primary comparison](../README.md). Both probes use
the same frozen compressed input and the same API lifecycle
within each row. The pinned comparison remains libzstd
1.6.0, one thread on i7-10700K, 64 KiB I/O and warmed
workspaces. The candidate and baseline match on retained
workspace capacity and on caller-visible decoded bytes.

| Control lifecycle | Rows | Candidate / baseline, paired 95% interval | Initially below 0.98x | Below after retiming |
| --- | ---: | ---: | ---: | ---: |
| Ordinary, history with extra capacity | 24 | 1.00909x [1.00525, 1.01293] | 1 | 0 |
| Buffered, staged output | 24 | 1.00084x [0.99722, 1.00485] | 3 | 0 |
| Resident, history output | 24 | 1.00676x [1.00340, 1.01003] | 1 | 0 |
| Ordinary, compact history | 24 | 0.99998x [0.99453, 1.00564] | 5 | 0 |
| Ordinary, staged full file | 24 | 1.00004x [0.99692, 1.00363] | 2 | 0 |
| Ordinary, staged 64 KiB and 1 MiB prefixes | 48 | 1.00420x [1.00279, 1.00575] | 4 | 0 |

Each of the 16 initially low control rows receives four AB and
four BA outer pairs on a separate physical core. The lowest
confirmed estimate is 0.98149x for buffered staged `ooffice`
L3 [0.97346, 0.98945], with its co-timed reference at 0.98716x.
The interval crosses 0.98x. The other 15 estimates are
at least 0.98532x. [Per-wire estimates and retimes](aggregate.json)

The archive retains rejected SMT windows and zero-row attempts.
The 48-row prefix lane completes 36 rows on CPU 5 and 12 on
CPU 1. The three primary retimes are in the
[separate primary record](../retime/aggregate.json).
These controls apply to the integrated comparison.
The standalone production-base candidate has its own verification.

```sh
epoch=docs/performance/decode/zstd-source-buffered-history-huffman-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
