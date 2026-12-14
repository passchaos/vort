# Source staged vector buffered layout controls

The original vector experiment gains 6.92% across 24 ordinary staged
rows, with reproducible regressions in buffered staging. The new
experiments keep the vector kernel and test its layout effects.
One gives the new vector driver a separate code section.
The other starts from the original vector candidate and aligns
the resident fused executor's function entry to 32 bytes.

Each variant compares against the same dual-page baseline
`a8881aa`, with the same frozen Silesia wires, warmed workspaces
and 64 KiB I/O. Both use a single i7-10700K thread with Zig 0.16.0
ReleaseFast for `skylake+pku+sgx`. The reference is libzstd 1.6.0.
Four AB and four BA process pairs qualify at no more than 1%
SMT sibling activity.

| Variant and route | Rows | Candidate / baseline | Co-timed libzstd | Minimum row | Below 0.98x |
| --- | ---: | ---: | ---: | ---: | ---: |
| Separate vector section, Ordinary staged pilot | 6 | 1.09549x | 0.99831x | 1.02462x | 0 |
| Separate vector section, Buffered staged full files | 5 | 0.96713x | 1.00360x | 0.94966x | 5 |
| Separate vector section, Buffered staged prefixes | 6 | 0.93488x | 0.99760x | 0.92833x | 6 |
| Aligned fused entry, Ordinary staged pilot | 6 | 1.08434x | 1.00756x | 1.01233x | 0 |
| Aligned fused entry, Buffered staged full files | 5 | 1.00595x | 1.00214x | 1.00148x | 0 |
| Aligned fused entry, Buffered staged prefixes | 6 | 1.00157x | 1.00976x | 0.98617x | 0 |

The normalized fused loops match across both variants and the
baseline. Moving the new driver alone leaves both existing
fused entries at offset 16 modulo 64. Explicit alignment puts
both at offset 32. The baseline's two offsets are 0 and 32.
The align32 experiment clears the focused controls, while
the wider matrix remains outstanding.

Both Debug Source suites pass, and both ReleaseFast probes
build successfully. Each raw archive holds the measured patch,
exact row results, rejected windows, and normalized disassembly.

[Separate section measurements](section/aggregate.json) · [Align32 measurements](align32/aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-vector-layout-20261214
for run in section align32
do
  (cd "$epoch/$run" && sha256sum -c SHA256SUMS)
  copy=$(mktemp -d)
  tar -xJf "$epoch/$run/raw.tar.xz" -C "$copy"
  bash "$copy/replay.sh"
  cmp "$copy/aggregate.json" "$epoch/$run/aggregate.json"
done
```
