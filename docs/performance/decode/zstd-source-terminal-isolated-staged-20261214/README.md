# Isolated Zstd terminal and staged sequence loops

Trial `8964f86` separates staged sequence execution from
the terminal optimization for history-backed output.
The original staged sequence policy stays in its own
typed loop. The trial passes 131 Debug Source tests and
builds its ReleaseFast probe. Eight selected staged
symbols match the normalized instructions and sizes of
stock `c501b58`. [Disassembly comparison](disassembly.json)

Both sides of each pair use identical full Silesia
wires, warmed workspaces and 64 KiB I/O. The reference
is libzstd 1.6.0. The single-thread probes use an
i7-10700K with Zig 0.16.0 ReleaseFast
`skylake+pku+sgx`. All rows receive four AB and four
BA outer pairs.

| CPU 13 probe group | Baseline | Wires | Trial / baseline, paired 95% interval |
| --- | --- | ---: | ---: |
| Buffered staged | `e6b0291` | 5 | 0.99311x [0.98902, 0.99715] |
| Buffered history | `9b286ba` | 3 | 1.00230x [0.99538, 1.00955] |

Four staged pilot rows clear 0.98x. Staged `mozilla` L19
is 0.96080x [0.95155, 0.97111]. Buffered-history
`ooffice` L19 is 0.97506x [0.96478, 0.98388].
CPU 1 supplies the independent retimes with the same
baseline in each lane.

| Independent control | Trial / baseline, paired 95% interval | Co-timed libzstd ratio |
| --- | ---: | ---: |
| Staged `mozilla` L19 | 0.96696x [0.95663, 0.97679] | 1.02162x |
| History `ooffice` L19 | 0.98773x [0.98279, 0.99287] | 0.99243x |

The remaining staged regression keeps this trial experimental.
All eight pilot rows and both independent retimes are included
in the replay. [Paired data](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-terminal-isolated-staged-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
