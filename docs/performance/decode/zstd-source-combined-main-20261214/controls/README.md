# Combined Zstd decoder controls and differential gates

The candidate is `e6b0291` and the stock probe is `c501b58`,
whose decoder source equals `663880a`. Both compile with Zig
0.16.0 ReleaseFast for `skylake+pku+sgx` and use warmed
workspaces, one i7-10700K thread, and 64 KiB callback limits.
Pairs share the exact frozen Silesia wire. The pinned reference
is libzstd 1.6.0, `01b7154f1172432f8abe9b3bb9909e14a1176b7d`.

The 120 cross-lifecycle controls supplement the two 24-wire
history matrices. The first pass checks fixed bytes, page
canaries, progress and callback counts. Sixteen conditions
start below 0.98x and receive four AB and four BA outer pairs.
The archive retains every low observation and rejected window.

| Control | Cases | Initial candidate / stock geometric mean | Initial points below 0.98x | Repeat points below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Buffered staged | 24 | 1.00630x | 4 | 1 |
| Ordinary history output | 24 | 1.00733x | 2 | 0 |
| Ordinary staged, full files | 24 | 0.99821x | 6 | 0 |
| Ordinary staged, 64 KiB and 1 MiB | 48 | 0.99883x | 3 | 0 |

The one buffered-history low point on `nci` L19 retimes
at 1.01878x. The remaining low point is **buffered staged
`mr` L19**. On CPU 2 it is 0.97219x [0.95864, 0.98286] with
co-timed libzstd at 1.02175x. On CPU 9 it is 0.97823x
[0.96815, 0.98795] with co-timed libzstd at 0.98054x. Both
Vort probes make 429 read and 257 write callbacks on the wire,
and give identical output and retained capacity. The combined
candidate remains below the 0.98x control floor on that row.
[Exact paired data](aggregate.json)

## Staged instruction comparison

The disassembly follows the direct call target of
`executeBufferedStagedBlock` in the measured binaries.
Seven compared staged support symbols preserve normalized
instructions and move to different addresses. Their names
and executable digests are in the replay archive. The
shared fused staged sequence symbol instead grows from
3,054 to 3,110 bytes. Its stack frame grows by 16 bytes,
and register allocation changes even though the bounded
vector copy applies only to history output. The single
low timing row and two changed binaries leave the
contribution of instruction selection and layout to be
measured independently. [Normalized comparison](disassembly.json)

ReleaseSafe Source portability passes 17/17 build steps
and 260/260 tests across native and i386, with WASI
execution. The fixed-libzstd Source/sink differential
passes 11/11 steps. These are focused checks for `e6b0291`.

```sh
epoch=docs/performance/decode/zstd-source-combined-main-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
