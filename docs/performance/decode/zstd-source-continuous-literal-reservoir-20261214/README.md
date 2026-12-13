# Zstd Source continuous literal reservoir

Trial `9381378` takes a different route from the
[eight-sequence scratch trial](../zstd-source-resident-literal-batches-20261214/README.md).
The ordinary history-backed staged loop keeps one resident
Huffman word across literal requests of any length and writes
them directly to the output block. Block-local FSE and match
execution retain their wire order. A partial cache result
publishes the exact consumed bit location before checked
refills. Stream boundaries and block completion also publish
that location. No additional retained workspace is required.

## Throughput

The baseline is `f2b8c4d`. Both probes use Zig 0.16.0
ReleaseFast for `skylake+pku+sgx`, pinned libzstd 1.6.0,
equal retained workspaces and the same 64 KiB I/O requests.
Each full-file row binds one frozen Silesia L3/L19 wire.
An independent physical core repeats six selected full-file
rows with four AB and four BA outer pairs each.

| Campaign | Wires | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 3 full matrix | 24 | 642.16 | 615.85 | 0.95902x [0.95296, 0.96486] | 53.60% |
| CPU 9 six-row repeat | 6 | 518.64 | 496.73 | 0.95776x [0.95350, 0.96214] | 50.03% |

Eighteen full-matrix estimates are below 0.98x. Four of
six repeated rows are below 0.98x, including `mr` L19
at 0.91364x while its co-timed reference reaches 1.00477x.
The full-matrix reference ratio is 1.00305x and the six-row
reference ratio is 0.99903x. The local experimental patch
adds a 3,687-byte loop and increases defined Zstd text
from 299,113 to 302,781 bytes. [All ratios](aggregate.json)

## Validation and next hotspot

The Debug Source suite passes 98/98 tests, including active
cache reuse for short and long runs, exact bit publication,
and retry at page and stream boundaries. Tests compare
callback offsets and request lengths. The measurement reports
confirm identical output, callbacks and retained workspaces
for all admitted rows.

Separate annotations of the existing `f2b8c4d` sequence loop use
the [recorded resident-batch baseline profiles](../zstd-source-resident-literal-batches-20261214/README.md).
The store for a 16-byte match copied from committed ring
history has the highest individual attributed sample share
within that loop for `dickens` (21.94%), `sao` (8.79%) and
`x-ray` (11.24%). The fractions describe instruction attribution
within the sampled symbol and include latency from neighboring
instructions. The next comparison can target cross-block match
handling, with cache and output-workspace effects controlled.

## Replay

```sh
epoch=docs/performance/decode/zstd-source-continuous-literal-reservoir-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/stability-ab.py" --out-dir "$copy/stability" --replay
for lane in primary stability
do
    python3 "$copy/exact_reports.py" "$copy/$lane" | cmp - "$copy/$lane-exact.json"
done
python3 "$copy/aggregate.py" primary stability | cmp - "$epoch/aggregate.json"
```
