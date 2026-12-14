# Zstd Source bounded staging vectors with dual-page Huffman

This experiment adds the separate whole-page staged history loop
to the dual-page Huffman candidate whose timed decoder is
`a8881aa`. The first staged block keeps its smaller sequence loop.
Later blocks may copy a 16-byte match vector when the complete
source vector belongs to the initialized prefix or physical ring
span and the entire store fits the admitted block ceiling.

Both probes decode the same frozen Silesia bytes with identical
bounded workspaces and 64 KiB I/O. One i7-10700K thread runs
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` against pinned
libzstd 1.6.0. Rejected SMT windows and exact progress checks
remain in the archive.

| Lifecycle | Rows | Initial candidate / baseline | Initial below 0.98x | Below after repeat |
| --- | ---: | ---: | ---: | ---: |
| Ordinary staged full file | 24 | 1.06920x | 0 | 0 |

The 24 ordinary staged target rows move from 594.72 to
635.87 MiB/s, reaching 55.76% of libzstd.
The paired 95% interval is [1.06452, 1.07362].
The six-wire pilot reaches 1.08679x.
The target retains identical callback counts, byte totals and
workspace sizes. The Debug Source suite passes 130/130 tests.
The ReleaseFast probe builds in 11/11 steps.

The [expanded controls](controls/README.md) reproduce buffered
regressions. This version stays experimental.
[Exact measurements](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-vector-on-dual-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
