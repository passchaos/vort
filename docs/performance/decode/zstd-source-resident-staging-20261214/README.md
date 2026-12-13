# Zstd Source resident input with staged output

This Source trial gives staged output the same borrowed compressed payload
used by the fused history path. It calls the existing staged block executor
and keeps the ordinary callback path available for checked replay. The
retained workspace capacities match the baseline.

The screen uses the four frozen input wires from the
[input and output comparison](../zstd-source-input-output-factors-20261214/README.md).
Vort and libzstd have the same workload and 64 KiB I/O settings throughout.
The libzstd 1.6.0 input adapter stays in callback mode. Vort binaries are
ReleaseFast for `skylake+pku+sgx` with the same benchmark-only PMU overlay.
Each row alternates old and new binaries in an A/B/B/A or B/A/A/B order
on logical CPU 7. Each group has six measured pairs after two warmups.
The aggregates use groups with at most 1% SMT sibling activity. The
archive keeps all groups and replays the aggregate.

| Frozen wire | Resident staged cycles, trial / baseline | Resident staged read calls | Ordinary staged cycles, trial / baseline |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB L3 | 0.7163x | 69 → 4 | 1.0005x |
| `ooffice` full L19 | 0.9651x | 6,014 → 232 | 1.0003x |
| `sao` full L3 | 0.7130x | 16,276 → 426 | 0.9973x |
| `x-ray` full L3 | 0.9707x | 3,980 → 3,245 | 0.9999x |

Runtime checks compare all output bytes, guards, and exact decode progress.
The Source tests cover sink retry with a held staged block, transient
source faults during checked replay, late corrupt Huffman data, rejected
dictionary/workspace alias, RLE-table replay, and a fused match sourced
from a caller dictionary. All 100 ReleaseSafe Source tests pass.
A second ReleaseFast build after the final test changes reproduces the
exact timed executable SHA-256. The local candidate commit is `da673b7`.

The ordinary callback control varies by less than 0.3% here. The performance
target is resident staging, with the four-wire screen limited to that mode
and its callback-staging control. The trial remains out of production.
On `x-ray`, the unfused literal path still owns the large Huffman blocks.
Follow-up should share the oversized split-page Huffman kernel across staged
and history-backed output while keeping compressed backing disjoint from
its decoded literals.

## Replay

```sh
epoch=docs/performance/decode/zstd-source-resident-staging-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/screen.py" --replay | cmp - "$epoch/screen.json"
```
