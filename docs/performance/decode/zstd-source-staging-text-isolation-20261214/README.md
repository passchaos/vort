# Oversized Zstd staged text placement

Trial `708a95b` puts the three additional staged
operations of `121b095` into the staged large-block
text section. The normal resident history sequence
function preserves its normalized instructions and
size relative to `6f5fb21`. The history sequence
function moves by 6,848 bytes and keeps the baseline
64-byte alignment phase. The earlier isolated
candidate moved it by 12,176 bytes. The trial passes
131 Debug Source tests and its ReleaseFast probe build.
[Disassembly comparison](disassembly.json)

The CPU 10 and CPU 11 timing windows use the same
frozen Silesia wires, warm workspaces, 64 KiB I/O
limits, one i7-10700K thread and pinned libzstd 1.6.0.
Both probes use Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. Each row receives four AB and
four BA outer pairs. Resident-history pairs use
resident input on both sides.

| Route and wire | Trial / history-only baseline, paired 95% interval | Co-timed libzstd ratio |
| --- | ---: | ---: |
| Resident history `webster` L19 | 0.96614x [0.94661, 0.98673] | 0.96015x |
| Resident history `osdb` L19 | 0.97417x [0.95404, 0.99213] | 0.96924x |
| Resident history `nci` L19 | 0.99828x [0.98342, 1.01386] | 1.00454x |
| Buffered staged `x-ray` L3 | 1.90803x [1.89252, 1.92230] | 0.99566x |
| Buffered staged `mozilla` L19 | 0.95214x [0.93338, 0.96943] | 1.00270x |
| Buffered staged `ooffice` L19 | 0.98319x [0.97501, 0.99216] | 1.00349x |

The controlled placement restores the baseline alignment phase.
The `webster` and `mozilla` absolute estimates remain under
0.98x. The trial remains experimental and the raw timing
windows and code comparison are retained. [Paired estimates](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staging-text-isolation-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
