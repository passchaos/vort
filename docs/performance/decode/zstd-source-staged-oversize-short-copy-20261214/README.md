# Bounded short matches in oversized Zstd staging

Trial `4fa70f8` adds a bounded 16-byte copy for staged
matches in the oversized sequence loop of `a7e2e4b`.
A complete vector needs initialized bytes on one side of
the history ring seam and room below the unpublished
output ceiling. The same bound covers the active staged
prefix. Other matches keep the existing exact execution.
The new control checks overlap, physical wrap, unused ring
bytes, and the first fully initialized history vector.
All 133 Debug Source tests and the ReleaseFast build pass.
[Exact frozen-wire coverage](../zstd-source-staged-oversize-copy-geometry-20261214/README.md)

The paired pilot uses the same five frozen full Silesia
wires, warmed workspaces, 64 KiB I/O caps, and one i7-10700K
thread. Both probes use Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. The pinned comparison is libzstd 1.6.0.
All rows receive four AB and four BA outer pairs. Three
rows qualify on CPU 6 and the final two on CPU 11.

| Buffered staged wire | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 1.12808x [1.12063, 1.13518] | 82.50% |
| `x-ray` L19 | 1.08540x [1.07707, 1.09420] | 54.87% |
| `ooffice` L3 | 1.03613x [1.02796, 1.04380] | 63.47% |
| `sao` L19 | 1.01346x [1.00429, 1.02348] | 51.40% |
| `nci` L19 | 1.00143x [0.98329, 1.01976] | 65.42% |

The five-wire geometric mean rises from 576.25 to 606.12
MiB/s, 1.05185x [1.04697, 1.05678], and reaches 62.66% of
libzstd. All measured output bytes, canaries, progress
and callback counts agree. [Exact paired results](aggregate.json)

## Full-file matrix

The 24-wire buffered staged matrix improves from 676.63 to
681.05 MiB/s geometrically, or 1.00654x [1.00197, 1.01140].
It reaches 60.12% of libzstd. Twelve rows qualify on CPU 6
and twelve on CPU 1. The full-matrix gains concentrate
on the oversized paths. Five initial rows are below 0.98x
and the full geometric mean stays below the 3% adoption
threshold. The trial remains experimental.
[Full-file estimates](full/aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-oversize-short-copy-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
