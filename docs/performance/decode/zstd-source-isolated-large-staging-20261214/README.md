# Isolated Zstd execution for oversized staged blocks

Trial `121b095` separates the large staged Huffman
transaction from the generic fused executor. The original
generic function is restored from the history-only source.
The large transaction checks that the buffered wire lies
within staging, moves remaining entropy bytes into the pages,
and commits history and tables only after decoding succeeds.
All 131 Debug Source tests pass. The ReleaseFast probe builds.

The comparison uses the history-only baseline at `6f5fb21`.
All eight selected staged symbols preserve their normalized
instructions and byte lengths. Addresses still move.
[Disassembly comparison](disassembly.json)

The paired CPU 10 measurements use frozen Silesia bytes,
warmed independent staging, one i7-10700K thread, 64 KiB
I/O caps, Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` and
pinned libzstd 1.6.0. Each wire has four AB and four BA
outer pairs. Exact plaintext, guards, progress and retained
capacities agree.

| Buffered staged wire | Trial / history-only baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 1.91923x [1.90076, 1.93906] | 72.97% |
| `mozilla` L19 | 0.99807x [0.98632, 1.00920] | 55.86% |
| `ooffice` L19 | 1.02835x [1.02013, 1.03757] | 55.34% |

The two [confirmed low rows](../zstd-source-staged-on-history-release-20261214/controls/README.md)
from the previous candidate clear 0.98x here. This comparison
covers the original weak rows and the largest target gain.
[Exact paired results](aggregate.json)

## Full-file matrix

The same binaries and frozen full-file Silesia L3/L19
wires complete a 24-row buffered staged matrix. The
geometric mean rises from 643.59 to 684.34 MiB/s, or
1.06332x [1.05733, 1.06936], and reaches 59.57% of libzstd.
The full `x-ray` L3 row improves 95.24% and reaches
73.07% of libzstd. The previous `mozilla` L19 and
`ooffice` L19 low rows reach 0.99862x and 1.01159x,
respectively. `mr` L3 and `nci` L19 independently retime
above 0.98x. Resident-history `webster` L19 remains below
the control floor. [Full-file estimates](full/aggregate.json)
· [Independent controls](controls/README.md)

```sh
epoch=docs/performance/decode/zstd-source-isolated-large-staging-20261214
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
