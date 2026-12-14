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
The complete 24-file matrix and cross-lifecycle controls
remain outstanding. [Exact paired results](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-isolated-large-staging-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
