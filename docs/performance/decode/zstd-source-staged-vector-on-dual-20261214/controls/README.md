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
| Ordinary staged 64 KiB and 1 MiB | 48 | 1.03657x | 1 | 0 |
| Ordinary history | 24 | 1.00546x | 2 | 0 |
| Buffered staged full file | 24 | 0.99588x | 8 | 5 |
| Buffered staged 64 KiB and 1 MiB | 48 | 0.98156x | 23 | 11 |
| Buffered history | 24 | 1.00225x | 3 | 0 |
| Resident history | 24 | 1.00246x | 4 | 0 |

The 24 ordinary staged target rows move from 594.72 to
635.87 MiB/s, reaching 55.76% of libzstd.
The paired 95% interval is [1.06452, 1.07362].
The six-wire pilot reaches 1.08679x.
The target retains identical callback counts, byte totals and
workspace sizes. The Debug Source suite passes 130/130 tests.
The ReleaseFast probe builds in 11/11 steps.

Across the target and controls, 41 initial points fall below 0.98x.
Independent repeats cover 28; 13 remain pending in this version.
The repeat for `default-full/65536/zstd/mozilla/full/3` is 0.97007x with co-timed libzstd at 1.00155x.
The repeat for `default-full/65536/zstd/mozilla/full/19` is 0.95359x with co-timed libzstd at 0.98785x.
The repeat for `default-full/65536/zstd/mr/full/3` is 0.97881x with co-timed libzstd at 0.99359x.
The repeat for `default-full/65536/zstd/nci/full/19` is 0.96896x with co-timed libzstd at 0.99033x.
The repeat for `default-full/65536/zstd/ooffice/full/19` is 0.94822x with co-timed libzstd at 0.99383x.
The repeat for `default-64k/65536/zstd/mozilla/65536/3` is 0.94034x with co-timed libzstd at 0.99704x.
The repeat for `default-64k/65536/zstd/mozilla/65536/19` is 0.92892x with co-timed libzstd at 0.99751x.
The repeat for `default-64k/65536/zstd/mr/65536/3` is 0.96825x with co-timed libzstd at 1.00618x.
The repeat for `default-64k/65536/zstd/mr/65536/19` is 0.96720x with co-timed libzstd at 0.99686x.
The repeat for `default-64k/65536/zstd/nci/65536/3` is 0.95733x with co-timed libzstd at 0.99782x.
The repeat for `default-64k/65536/zstd/nci/65536/19` is 0.93770x with co-timed libzstd at 0.99621x.
The repeat for `default-64k/65536/zstd/ooffice/65536/3` is 0.95794x with co-timed libzstd at 1.01277x.
The repeat for `default-64k/65536/zstd/ooffice/65536/19` is 0.94018x with co-timed libzstd at 1.00317x.
The repeat for `default-64k/65536/zstd/osdb/65536/19` is 0.97432x with co-timed libzstd at 1.00386x.
The repeat for `default-64k/65536/zstd/reymont/65536/3` is 0.97091x with co-timed libzstd at 1.00234x.
The repeat for `default-64k/65536/zstd/reymont/65536/19` is 0.96134x with co-timed libzstd at 0.99644x.
The reproduced buffered regressions keep this version experimental.
The archived normalized buffered loops match while their linked addresses change.
Timing of the remaining rows stopped when prior rejected cores exhausted the selector.
The [paired layout experiments](../../zstd-source-staged-vector-layout-20261214/README.md)
cover the isolated driver section and the 32-byte fused-entry alignment.
[Exact measurements](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-vector-on-dual-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
