# Cross-lifecycle Zstd staged controls on the history-only source

The campaign compares staged candidate `7090197` with
the source-identical history-only probe at `6f5fb21`.
Both use frozen Silesia L3/L19 bytes, warmed workspaces,
64 KiB I/O limits, Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`, one i7-10700K thread and pinned libzstd
1.6.0. The controls verify output, guard bytes, progress and
retained capacity.

| Lifecycle | Conditions | First candidate / baseline | First points below 0.98x | Repeats below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Buffered staged | 24 | 1.04681x | 6 | 2 |
| Buffered history | 24 | 0.99742x | 4 | 0 |
| Resident history | 24 | 0.99359x | 6 | 0 |
| Ordinary history | 24 | 1.00139x | 2 | 0 |
| Ordinary staged full | 24 | 0.99871x | 3 | 0 |
| Ordinary staged prefixes | 48 | 1.00182x | 4 | 0 |

Twenty-five low first estimates are timed independently
with four AB and four BA outer pairs. All 144 cross-lifecycle
controls clear the 0.98x point floor after retiming. Two
buffered staged target rows remain below it.

| Buffered staged full file | Independent ratio, paired 95% interval | Co-timed libzstd ratio |
| --- | ---: | ---: |
| `mozilla` L19 | 0.96141x [0.94952, 0.97397] | 0.97593x |
| `ooffice` L19 | 0.96453x [0.95492, 0.97382] | 0.99531x |

The `mozilla` row makes 25 extra one-byte reads. The
`ooffice` row makes 62 fewer reads and consumes three
fewer bytes through the read callback. The staged sequence
kernel and six other selected staged symbols match the
normalized instructions in the history-only probe.
The staged entry has different normalized instructions
and retains its original size. The follow-up isolates
oversized execution from the ordinary fused executor.
[Paired controls](aggregate.json) · [Disassembly comparison](disassembly.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-on-history-release-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
