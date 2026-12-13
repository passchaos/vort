# Zstd oversized Huffman literal span consumption

The trial `00caa00` keeps the previous split-page block layout and
consumes the decoded literal spans in order. The sequence loop
advances the current span directly. A cold helper handles the one
crossing. When both spans are bounded, a short literal run can use
a 16-byte move in the unpublished staging block. Exact copies own
the split, the output ceiling, and the final literal tail. The
experiment applies to opted-in buffered four-stream blocks.

The ReleaseFast probe is freshly compiled using a unique local Zig
cache. An initial check reused a cache rooted at a different source
worktree. It reported 99 tests and produced the previous executable
hash. The accepted build produces its own hash and the Source suite
runs 100/100 tests, including the new literal span boundaries. The
previous cache receipt remains in the archive.

Defined Zstd text is 257,678 bytes versus 245,465 in the whole-page
baseline (+4.975%). The oversized sequence loop shrinks from 3,115
bytes in the compact trial to 2,989 bytes.

## Throughput

The two 24-case full-file staged buffered matrices use frozen
Silesia L3 and L19 wires, one i7-10700K thread, Zig 0.16.0 ReleaseFast
on `skylake+pku+sgx`, and pinned libzstd 1.6.0. Decoder workspaces
have the same retained sizes. Every qualified probe checks all output
bytes, guards, progress, and callback totals. Rejected windows remain
in the raw archive.

| Full-file matrix | Candidate / whole-page baseline | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Initial, CPU 4 | 1.03546x | [1.02983, 1.04077] | 59.78% |
| Independent, CPU 14 | 1.04226x | [1.03591, 1.04928] | 59.82% |

In the independent matrix, `x-ray` L3 improves 66.74% and reaches
73.63% of libzstd. Its read callbacks drop from 3,868 to 263.
`ooffice` L3 improves 18.97%, with read callbacks dropping from
1,610 to 245. Write callback counts and bytes match on both rows.

All six distinct full-file rows initially below 0.98x clear the
floor on subsequent independent retiming. `webster` L19 passes
on a fourth physical core at 1.02927x [1.00840, 1.05206].

## Controls

| Control | Cases | Initial geometric mean | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Buffered staged, 1 MiB | 24 | 1.04836x | 0 |
| Buffered staged, 64 KiB | 24 | 1.00656x | 0 |
| Ordinary staged, full file | 24 | 1.00925x | 0 |
| Ordinary history output, full file | 24 | 0.99937x | 3 |
| Ordinary staged, 1 MiB | 24 | 1.00517x | 1 |
| Ordinary staged, 64 KiB | 24 | 1.01155x | 0 |
| Buffered history output, full file | 24 | 1.00411x | 4 |
| Resident linear | 4 | 1.00675x | 0 |
| Resident wrapped | 20 | 1.01026x | 1 |

All nine initially low control rows clear 0.98x after isolated
retiming. The lowest final point estimate is buffered history
`dickens` L19 at 0.98032x [0.96682, 0.99531]. Its interval
includes values below the floor. Buffered history `ooffice`
L19 rises from 0.92765x to 1.02769x [1.01602, 1.03896].
The normalized instruction listings of the buffered history and
common fused dispatch functions match the whole-page baseline.
Load addresses differ.

The small-buffer campaign uses two continuation runs after SMT
activity exceeds 1%. It preserves the 24 qualified 1 MiB rows
and moves the outstanding 64 KiB rows to a different core.
Workspaces, reference library, and fixture hashes remain fixed.

## Validation and replay

The ReleaseSafe Source gate succeeds in 17/17 steps. Native and
i386 each pass 129 tests. The WASI runner completes successfully.
The pinned libzstd Source/sink differential passes 11/11 steps.
The production branch remains subject to full release validation.

Run from a checkout with the frozen decode helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-huffman-spans-20261214
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
python3 "$vort_copy/aggregate.py" | cmp - "$vort_epoch/aggregate.json"
```
