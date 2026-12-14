# Direct match copying in buffered Zstd staging

The combined `e6b0291` decoder retains bounded vector copying
for history output. Its staged sequence function changes
machine code after sharing the copy wrapper and leaves
`mr` L19 at 0.97823x in the independent buffered staged
control. Trial `5be73c0` selects the history helper through
the compile-time output type and restores the direct
staged match-copy call. [Combined controls](../zstd-source-combined-main-20261214/controls/README.md)

In matched ReleaseFast binaries, all eight selected staged
symbols have the same normalized instructions as stock
`c501b58`. The staged sequence symbol returns to 3,054 bytes
and its address still moves by 912 bytes. The comparison
preserves relative branch changes and normalizes absolute
relocations and generic symbol IDs. The source passes all
130 Debug Source tests and builds the ReleaseFast probe.

The pairs share the exact compressed and decompressed
bytes, warmed workspaces, 64 KiB I/O caps, one i7-10700K
thread and pinned libzstd 1.6.0. Both Vort builds use Zig
0.16.0 ReleaseFast for `skylake+pku+sgx`. All rows receive
four AB and four BA outer pairs.

| Buffered staged wire vs stock, CPU 3 | Trial / stock, paired 95% interval | Co-timed libzstd ratio |
| --- | ---: | ---: |
| `mr` L19 | 0.99862x [0.98572, 1.01258] | 1.00652x |
| `sao` L19 | 1.00358x [0.99587, 1.01149] | 1.00922x |
| `dickens` L19 | 0.97739x [0.95672, 0.99810] | 0.98425x |

The three history-output controls compare the new trial
directly with `e6b0291` on CPU 15. They reach 0.99415x
[0.99036, 0.99791] in geometric mean. Their lowest point
is `sao` L3 at 0.98985x. On independent CPU 13,
`dickens` L19 reaches 1.00224x [0.98713, 1.01725] and
`mr` L19 reaches 1.00058x [0.99076, 1.01091]. Each
co-timed libzstd estimate is within 0.2% of parity.
The full control matrix remains outstanding.
[Paired estimates](aggregate.json) · [Retimes](retime/aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-codegen-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
