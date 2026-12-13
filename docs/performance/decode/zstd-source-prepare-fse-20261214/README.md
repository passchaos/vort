# Zstd Source FSE tables prepared in place

The `0563bb0` trial builds the literal-length, offset and
match-length tables directly in its pending metadata. Repeat
mode copies the active entries of the selected previous tables.
The checked metadata reader and frame publication stay in use.
The baseline is the dual-page Huffman trial `1160229`.

The screen uses the frozen full-file `sao` and `ooffice` L3
wires, 64 KiB I/O, one i7-10700K thread and warmed decoders.
Both probes use Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`.
The pinned comparator is libzstd 1.6.0. Ordinary callbacks
use compact history output and no extra history blocks.
Buffered callbacks use history output with two extra blocks.
Each row has four AB and four BA outer pairs, validates
exact decoded bytes and preserves workspace sizes.

| Lifecycle and wire | Candidate / baseline, paired 95% interval | Co-timed reference |
| --- | ---: | ---: |
| Ordinary `sao` | 0.99425x [0.98780, 1.00073] | 1.01155x |
| Ordinary `ooffice` | 0.98499x [0.97723, 0.99261] | 0.97522x |
| Buffered `sao` | 0.98317x [0.97767, 0.98884] | 1.01597x |
| Buffered `ooffice` | 0.97002x [0.96287, 0.97685] | 0.98409x |

The ordinary screen reaches 0.98961x on CPU 14. The
buffered screen reaches 0.97658x on CPU 13. The first
ordinary attempt on CPU 1 yields zero qualified rows
after three windows over the 1% sibling activity limit.
An independent confirmation of the four wire and lifecycle
combinations is queued.

The compiled compressed-block preparation symbol shrinks
from 12,864 to 10,778 bytes. The paired decode results
favor the baseline on all four rows. The candidate remains
experimental. [Exact symbol sizes](code-size.json) · [Paired samples](aggregate.json)

The native Debug Source gate passes 136/136 tests. It checks
Repeat mode and active table entries against a slice oracle,
including mixed table modes, spare entries, read errors,
and error priority. The ReleaseFast build completes and
all qualified benchmark children verify the full plaintext.

```sh
epoch=docs/performance/decode/zstd-source-prepare-fse-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
