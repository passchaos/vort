# Zstd dual-page Huffman after whole sequence page publication

The experiment `a8881aa` builds on the published whole sequence
page decoder at `795c88b`. That baseline's timed executable
`b7e31df` has identical source and build inputs. Both sides
retain the same bounded workspaces and exact frozen Silesia L3
and L19 compressed bytes. The reference is pinned libzstd 1.6.0
on one i7-10700K thread with 64 KiB I/O. Vort uses Zig 0.16.0
ReleaseFast and `skylake+pku+sgx`.

| Input and output route | Rows | Initial candidate / baseline | Initial points below 0.98x | Points below after repeat |
| --- | ---: | ---: | ---: | ---: |
| Buffered history with block reads | 24 | 1.02187x | 3 | 0 |
| Ordinary history | 24 | 0.99909x | 3 | 0 |
| Resident history | 24 | 0.99318x | 4 | 0 |
| Buffered staged | 24 | 1.00454x | 2 | 0 |
| Ordinary staged | 24 | 1.00569x | 3 | 0 |
| Ordinary staged prefixes | 48 | 1.00284x | 4 | 0 |

The target's 24-row conditional 95% interval is
[1.01758, 1.02617]. The candidate improves `x-ray` full L3
1.68213x and reaches 82.89% of libzstd on that row.
The six-row pilot improves 1.10386x. Across the full target,
Vort moves from 788.94 to 806.19 MiB/s and reaches 71.20%
of libzstd. Both Vort binaries check full plaintext, bounds,
progress and retained workspace sizes.

The 144 cross-lifecycle controls and 24 target rows have
19 initial points below 0.98x. All clear that floor on independent
retiming. The 129-test Debug Source suite and ReleaseFast probe build pass.
The ReleaseSafe portability, differential and full repository gates now
return terminal success on the rebased source. The full gate succeeds in
all 572 steps with 6,541 passing tests and two skips. The subsequent rebase
changes only documentation; production source and build inputs remain
identical to the tested revision. The candidate remains on its experiment
branch pending the release decision.
[Exact rows](aggregate.json) · [Release receipts](release-validation.json)

```sh
epoch=docs/performance/decode/zstd-source-dual-page-on-current-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
