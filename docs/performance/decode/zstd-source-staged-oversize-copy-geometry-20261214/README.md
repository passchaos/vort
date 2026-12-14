# Zstd short-copy coverage in oversized staged blocks

The analysis uses the byte-identified Silesia full-file wires from
the [staged dual-page matrix](../zstd-source-staged-dual-page-20261214/README.md).
It builds the actual FSE decode tables with the pinned libzstd 1.6.0
library. The script loads the reference tables at source revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, checks every wire hash,
consumes every sequence bitstream to its exact marker, and verifies
sequence lengths against each decoded block size. Ring positions follow
the dictionary-free staged output geometry with 64 KiB entropy pages.
The raw rows model admission in the separate
[raw literal candidate](../zstd-source-staged-large-raw-20261214/README.md).

| Wire and large block route | Blocks | Matches into retained history | Fit one initialized 16-byte load and store |
| --- | ---: | ---: | ---: |
| `x-ray` L3 Huffman | 64 | 220,960 | 220,925 |
| `x-ray` L19 Huffman | 39 | 521,976 | 521,888 |
| `x-ray` L19 raw | 19 | 258,742 | 258,693 |
| `sao` L19 Huffman | 9 | 58,298 | 58,287 |
| `sao` L19 raw | 16 | 114,087 | 114,071 |
| `ooffice` L3 Huffman | 19 | 46,823 | 45,209 |

`nci` L19 contains no eligible oversized blocks and supplies
a control for changes to this route. The geometry also counts
short matches whose source is already in the active staging
prefix. The LBR samples place 1,220 samples at the two historical
ring copy sites on `x-ray` L19 and 388 on L3. These counts locate
the work affected by the bounded-copy candidate. The end-to-end
effect remains subject to the paired timings.
[Complete geometry](geometry.json) · [Call site attribution](../zstd-source-staged-large-raw-20261214/README.md#cycle-samples-from-the-baseline)

The replay reads the identified frozen wire files and pinned
libzstd binary from the fixture manifest. The archived metadata
and reference source files match those used for the count.

```sh
epoch=docs/performance/decode/zstd-source-staged-oversize-copy-geometry-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/geometry.json" "$epoch/geometry.json"
```
