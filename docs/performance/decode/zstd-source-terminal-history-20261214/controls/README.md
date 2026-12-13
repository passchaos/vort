# Terminal sequence cross-lifecycle controls

This campaign compares terminal specialization `9b286ba`
to the combined `e6b0291` binary. Both use identical
Silesia wires, one i7-10700K thread, warmed workspaces,
64 KiB I/O caps, Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`, and pinned libzstd 1.6.0.

Twenty-eight initially low rows receive four AB and four BA
outer pairs on separate cores. The campaign retains the
qualified estimates and the rejected windows.

| Lifecycle | Conditions | Initial candidate / baseline | Initial points below 0.98x | Repeats below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Buffered history | 24 | 1.03115x | 0 | 0 |
| Resident history | 24 | 1.02401x | 2 | 0 |
| Buffered staged | 24 | 0.98462x | 11 | 7 |
| Ordinary history output | 24 | 1.00339x | 5 | 0 |
| Ordinary staged full file | 24 | 0.99286x | 6 | 0 |
| Ordinary staged prefixes | 48 | 0.99986x | 4 | 0 |

The remaining buffered staged full-file estimates are
`dickens` L19 at 0.97131x, `mozilla` L19 at 0.95301x,
`reymont` L3 at 0.96440x, `samba` L3 at 0.96520x,
`sao` L3 at 0.97339x, `webster` L19 at 0.97198x, and
`xml` L3 at 0.97445x. The `mozilla` L19 co-timed libzstd
estimate is 0.99391x. These are regressions in the
buffered staged control group. [Paired measurements](aggregate.json)

The normalized disassembly comparison follows the direct
call from the buffered staged entry. Seven staged support
symbols preserve their normalized instruction streams.
The staged sequence kernel grows by 79 bytes after a
refactor that moves the last history sequence out of the
loop. The comparison records both instruction selection
and address changes. A follow-up trial separates the
staged and history loops at the call site.
[Staged disassembly](disassembly.json)

```sh
epoch=docs/performance/decode/zstd-source-terminal-history-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
