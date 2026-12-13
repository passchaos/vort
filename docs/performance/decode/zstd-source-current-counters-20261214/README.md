# Per-decoder Zstd hardware counters after the short-match trial

The diagnostic build uses the `f2b8c4d` decoder sources. The only
source overlay adds grouped opening-thread userspace PMU counters
to the benchmark tool. Data are collected on CPU 12 with sibling
CPU 4, using a single i7-10700K thread, Zig 0.16.0 ReleaseFast
for `skylake+pku+sgx`, and pinned libzstd 1.6.0. Each comparison
uses the same compressed and original bytes and a warmed decoder.
The timed region includes adapter and sink work. Exact-byte
verification and canary checks run after the kernel counters stop.

The 64 KiB wire uses 64 iterations per batch and the full files
use four. Six measured samples follow two warmups. Event groups
collect cycles and instructions with branches or branch misses.
Each reported group has equal enabled and running counts and at
most 1% sibling activity. Four of the 24 groups exceed the
activity limit. They remain in the raw archive and the replay
chooses the other group for each affected row as needed.

| Matched wire | Ordinary Vort / libzstd instructions / cycles | Buffered staged instructions / cycles | Resident history-output instructions / cycles |
| --- | ---: | ---: | ---: |
| `dickens` 64 KiB L3 | 1.89x / 2.41x | 1.39x / 1.76x | 1.42x / 1.81x |
| `ooffice` full L19 | 1.82x / 1.95x | 1.51x / 1.90x | 1.40x / 1.59x |
| `sao` full L3 | 1.83x / 2.38x | 1.52x / 1.73x | 1.38x / 1.50x |
| `x-ray` full L3 | 1.67x / 2.14x | 1.67x / 2.13x | 1.20x / 1.32x |

The input and output choices affect which Vort decoder block path
runs. Both sides receive resident input in the resident mode.
Vort also reserves history as the output in that mode. The
diagnostic uses the whole-page plus ring candidate, which lacks
the separate oversized four-stream Huffman trial. The near-equal
ordinary and buffered `x-ray` L3 ratios describe this build.

Extra Vort instructions remain even in the resident configuration.
The resident comparison changes both input availability and output
geometry. Use it to prioritize an output-history and sequence
executor comparison, while measuring the two effects independently.
The ordinary full-file throughput gate remains the
[short-match candidate comparison](../zstd-source-ring-isolated-20261214/README.md).

## Replay

```sh
epoch=docs/performance/decode/zstd-source-current-counters-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/measure.py" --replay | cmp - "$copy/summary.json"
python3 "$copy/compact.py" | cmp - "$epoch/counters.json"
```
