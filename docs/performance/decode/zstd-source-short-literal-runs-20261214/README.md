# Zstd short Huffman literal runs in staged whole-page execution

The trial adapts the earlier
[short-run reservoir cache](../zstd-source-huffman-screen-20261213/README.md)
to base `f2b8c4d`, which borrows fully loaded sequence pages and
uses bounded short copies from committed history. A separate staged
kernel keeps Huffman bits live across requests for one to four
literals. Admission requires a complete sequence page, a Huffman
literal cursor, and committed frame history. Checked execution
handles long runs, source refills, stream ends and errors.

The trial adds a 3,191-byte loop in its own section. The existing
short-vector, first-block, linear-history and wrapped-history
whole-page functions retain their original sizes and alignment
modulo 32. Total defined Zstd text grows from 299,113 to 302,285
bytes (+1.06%).

The pairing uses the 24 frozen full-file Silesia L3/L19 wires,
64 KiB callback caps, identical retained workspaces, Zig 0.16.0
ReleaseFast for `skylake+pku+sgx`, and pinned libzstd 1.6.0 on one
i7-10700K thread. The primary CPU 15 matrix rises from 634.55 to
635.05 MiB/s, or 1.00079x [0.99574, 1.00623]. It reaches 56.88% of
the co-timed reference.

| Full L3 wire | Baseline MiB/s | Trial MiB/s | Trial / baseline |
| --- | ---: | ---: | ---: |
| `dickens` | 543.96 | 539.05 | 0.99097x |
| `sao` | 363.99 | 364.10 | 1.00029x |
| `x-ray` | 353.73 | 363.35 | 1.02721x |

The 98-test Debug Source suite passes. The cached cursor is
compared with checked output, exact bit consumption, callback
counts, refill and stream-transition retry, and guarded buffers.
Every qualified primary probe retains the same workspaces, uses
the same callback counts on both sides and verifies all output.

The same 24 fields on CPU 9 measure 633.40 → 637.49 MiB/s,
or 1.00645x [1.00100, 1.01152], and 56.72% of the reference.
In that repeat, L3 `dickens`, `sao` and `x-ray` measure 1.03189x,
1.00438x and 1.04821x. Five absolute estimates fall below 0.98x
in each matrix. The lowest are `mr` L19 at 0.94084x with the
co-timed reference at 0.95636x, and `sao` L19 at 0.87034x with
the reference at 0.89023x. The trial remains experimental.
[All estimates and intervals](aggregate.json)

## Cycle sampling

At equal work on three L3 inputs, the sum of samples in the
Vort whole-page loop and checked literal functions changes as
shown below. The same period and corpus are used on CPU 9.
Sampling also includes the library reference, adapters and
validation, and reports zero lost samples.

| Full L3 wire | Baseline samples | Trial samples |
| --- | ---: | ---: |
| `dickens` | 5,139 | 5,146 |
| `sao` | 4,982 | 4,790 |
| `x-ray` | 6,717 | 6,284 |

The raw `x-ray` annotation attributes significant checked-copy
samples to the five-symbol loop and its bit reload. `sao` also
retains a large checked literal cost. `dickens` is dominated by
the combined whole-page loop after both changes in code shape.
The next experiment evaluates an incrementally tracked position
for long-run reloads while preserving the checked paged tail.
The archived profiles keep the raw PC data and symbol lists.

## Replay

```sh
epoch=docs/performance/decode/zstd-source-short-literal-runs-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for lane in primary confirmation
do
    python3 "$copy/control-ab.py" --out-dir "$copy/$lane" --replay
    python3 "$copy/exact_reports.py" "$copy/$lane" | cmp - "$copy/$lane-exact.json"
done
python3 "$copy/aggregate.py" primary confirmation | cmp - "$epoch/aggregate.json"
python3 "$copy/profile/summarize.py" | cmp - "$copy/profile/counts.json"
```
