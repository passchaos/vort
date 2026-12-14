# Resident staging cross-lifecycle controls

The paired probes use Vort `121b095` and `b650736`, the frozen
Silesia L3/L19 wires, identical retained workspace sizes, 64 KiB
I/O limits, and one i7-10700K thread. Zig 0.16.0 ReleaseFast targets
`skylake+pku+sgx`. The comparator is pinned libzstd 1.6.0.

All 168 controls qualify for timing. The 21 initial points below
0.98x receive independent timing with four AB and four BA outer
pairs. Seven stay below the control floor. The candidate remains
experimental.

| Lifecycle | Cases | Initial candidate / baseline | Initial points below 0.98x | Repeat points below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Ordinary staging | 24 | 1.00020x | 6 | 1 |
| Buffered staging | 24 | 1.00156x | 7 | 6 |
| Buffered history | 24 | 1.00186x | 2 | 0 |
| Resident history | 24 | 1.00277x | 0 | 0 |
| Ordinary history output | 24 | 0.99669x | 3 | 0 |
| Ordinary staging prefixes | 48 | 1.00127x | 3 | 0 |

| Lifecycle and wire | Initial | Independent repeat | Repeat 95% interval | Co-timed libzstd |
| --- | ---: | ---: | --- | ---: |
| Ordinary staging, `reymont` L3 | 0.97356x | 0.96631x | [0.95731, 0.97488] | 0.97077x |
| Buffered staging, `mozilla` L3 | 0.97511x | 0.97800x | [0.96820, 0.98898] | 0.99730x |
| Buffered staging, `mozilla` L19 | 0.97505x | 0.97979x | [0.96777, 0.99099] | 1.02979x |
| Buffered staging, `nci` L19 | 0.96406x | 0.97418x | [0.95246, 0.99613] | 0.98734x |
| Buffered staging, `ooffice` L3 | 0.94642x | 0.96775x | [0.96000, 0.97502] | 1.00025x |
| Buffered staging, `ooffice` L19 | 0.96554x | 0.95942x | [0.95034, 0.96654] | 0.99572x |
| Buffered staging, `xml` L19 | 0.94398x | 0.97387x | [0.95420, 0.98827] | 0.99093x |

The buffered staging `ooffice` L19 control repeats at 0.95942x
with co-timed libzstd at 0.99572x. The archive retains the
qualified and rejected timing windows. [Paired estimates](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-resident-staged-split-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
