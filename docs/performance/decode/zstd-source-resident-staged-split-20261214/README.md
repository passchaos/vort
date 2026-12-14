# Resident Zstd input with independent staged output

Trial `b650736` extends the independent staging route
of `121b095` to explicit resident input. Four-stream
Huffman literals can use both entropy pages while the
sequence bytes remain in the borrowed compressed
buffer. The normal fused resident path handles eligible
raw and single-page Huffman blocks. Trials that decline
or fail keep the source callback for checked replay.

A focused split fixture admits the first block with
exact page capacity and declines it when one byte is
removed. The test forbids reading the payload through
the callback, checks pending block state after a failed
replay, and verifies exact output on retry. All 132 Debug
Source tests and the ReleaseFast build pass.

Both binaries receive the exact same frozen wires and
retained workspaces. The resident lane uses resident
input for both Vort and pinned libzstd 1.6.0, independent
staging and zero extra history blocks. The callback
control also matches input and output geometry. The
probes use 64 KiB I/O limits, one i7-10700K thread and
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`.
Each row has four AB and four BA outer pairs.

| Route and CPU | Rows | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Resident staged, CPU 15 | 8 | 292.29 | 464.70 | 1.58987x [1.58442, 1.59566] | 59.35% |
| Ordinary staged, CPU 10 | 3 | 509.10 | 514.87 | 1.01134x [1.00352, 1.01913] | 42.00% |

Resident staged `x-ray` L3 improves from 288.06 to
558.74 MiB/s, or 1.93967x, and reaches 72.68% of libzstd.
Its read calls fall from 3,980 to 69. The block census
identifies 53 split-page blocks producing 6,946,816
of its 8,474,240 output bytes. The slowest resident
improvement is `mozilla` L19 at 1.38553x. Its callback
count falls from 102,175 to 9,917. The ordinary
controls clear the 0.98x point-estimate floor.
[Paired results](aggregate.json) · [Admission census](resident-admission.json)

## Full-file matrix

All 24 frozen Silesia L3/L19 wires qualify. Twelve rows
run on CPU 13 and twelve on CPU 12. The same paired
binaries and resident staging geometry move from
462.41 to 689.27 MiB/s, or 1.49062x [1.48289, 1.49920].
The trial reaches 59.63% of libzstd. Every point meets
the 0.98x floor.

The full-file `x-ray` L3 pair moves from 296.38 to
577.11 MiB/s and reaches 72.44% of libzstd.
`x-ray` L19 moves from 233.26 to 358.84 MiB/s.
Seven of 168 cross-lifecycle controls stay below 0.98x
after independent retiming. [Full-file estimates](full/aggregate.json)
· [Cross-lifecycle controls](controls/README.md)

```sh
epoch=docs/performance/decode/zstd-source-resident-staged-split-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
cmp "$copy/resident-admission.json" "$epoch/resident-admission.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
