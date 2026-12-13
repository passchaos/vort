# Zstd buffered staged dispatch across the frozen Silesia wires

This census maps the decoded blocks in the 24 frozen full-file
Silesia L3/L19 wires to the admission and page-capacity checks
in `a7e2e4b`. It models 64 KiB literal and sequence pages and
a staging allocation of up to 128 KiB. The analysis verifies
the SHA-256 of each frozen wire and of libzstd 1.6.0. It uses
`HUF_readStats` from that pinned build to read the table depth
and carries that depth forward for treeless literal sections.

| Frozen L19 wire | Oversized raw literal blocks | Decoded output, bytes | Share of file output |
| --- | ---: | ---: | ---: |
| `x-ray` | 19 | 2,490,368 | 29.39% |
| `sao` | 16 | 2,097,152 | 28.92% |
| `mozilla` | 25 | 2,994,924 | 5.85% |
| `samba` | 9 | 1,125,264 | 5.21% |

These blocks exceed the single sequence-page admission in
`a7e2e4b` and use checked paging. A direct-read trial can use
existing pages for their literal runs and reverse sequences.
The [older raw admission experiment](../zstd-source-oversize-raw-20261213/README.md)
measured a different staged baseline and exposed two control
regressions. This census selects fresh cases for an incremental
comparison with the current staged decoder.

On `x-ray` L3, the oversized Huffman blocks regenerate
5,192,163 Huffman literal bytes. There are 2,813,834 bytes
from 9-bit trees and 2,378,329 bytes from 10-bit trees.
The existing 7-bit wide two-symbol kernel has zero
coverage on those blocks. Eleven blocks use contiguous
literal output, 35 split between whole streams, and 18
use the staging suffix for the one straddling stream.
The census predicts admission from block structure
and page capacity. Runtime throughput and cycles need
separate sampling. [Complete data](census.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-route-census-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/route-census.py" "$copy/frozen.json" "$copy/blocks.json" | cmp - "$epoch/census.json"
```
