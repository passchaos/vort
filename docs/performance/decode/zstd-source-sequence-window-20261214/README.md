# Zstd reverse sequence window across fused Source sequences

The candidate keeps the unused bits of a reverse sequence word
after decoding each sequence. A cache miss refills from eight
bytes already resident in the input. A wide field group or
physical stream tail still uses the exact reader when it cannot
fit the cached word. The checked fallback invalidates the cached
bits before continuing. The experiment changes the fused Source
block executor and compares with the production-equivalent
`402f551` probe, whose source, tools, and build files match
`36d9acd`.

Both Vort probes use the same buffers and frozen Silesia wires.
The pinned reference is libzstd 1.6.0. All cases use 64 KiB I/O,
retained workspaces, and one i7-10700K thread. Zig 0.16.0
ReleaseFast targets `x86_64-linux-gnu` with `skylake+pku+sgx`.
Each row uses four AB and four BA outer pairs. Rejected
windows with more than 1% sibling activity stay in the archive.

| Route | Rows | Trial / baseline, paired 95% interval | Co-timed libzstd | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Buffered history | 4 | 0.96906x [0.96540, 0.97296] | 1.00933x | 62.29% |
| Buffered staging | 4 | 0.99748x [0.99352, 1.00156] | 0.99014x | 55.78% |
| Ordinary staging controls | 2 | 1.01677x [1.00864, 1.02520] | 1.03005x | 43.68% |

The buffered-history regressions include `ooffice` L19 at
0.95811x, `mozilla` L19 at 0.96126x, and `dickens` L3 at
0.95901x. Their co-timed libzstd estimates are 1.00546x,
1.01532x, and 1.00609x. The two emitted fused sequence
instantiations total 5,597 bytes in the baseline and
5,682 bytes in the trial. The paired timings do not isolate
why throughput drops. The trial stays experimental.
[Paired estimates](aggregate.json)

The Debug Source suite passes 127/127 tests, including
exact reverse-field comparisons across all byte alignments,
all marker positions, cache hits, refills, wide groups,
and short tails. The ReleaseFast probe builds successfully.

```sh
epoch=docs/performance/decode/zstd-source-sequence-window-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
