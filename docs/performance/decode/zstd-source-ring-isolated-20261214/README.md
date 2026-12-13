# Zstd Source short history matches with separate sequence loops

The candidate `f2b8c4d` isolates the bounded short-match vector copy
in a separate fresh-block executor. A block with committed history
can use the vector loop. The first block uses the original-size
2,842-byte sequence function. The history function measures 3,000
bytes, and defined Zstd text grows 3,058 bytes (+1.25%). The previous
[ring-match evidence](../zstd-source-ring-matches-20261214/README.md)
records the reproducible small-block regressions and the alternative
that left both loops in one function.

## Fully paired timing

The 24-case matrices use frozen Silesia L3 and L19 wires, warmed
caller-owned workspaces, identical 64 KiB callback caps, and a single
i7-10700K thread. The probes use Zig 0.16.0 ReleaseFast for
`x86_64-linux-gnu`, `skylake+pku+sgx`, and pinned libzstd 1.6.0.
Each child verifies all output bytes, guards, input consumption, and
callback progress. Both full-file matrices also verify that Vort's
workspace capacities and exact callback counts match across variants.

| Ordinary staged matrix | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 5 | 593.66 | 645.61 | 1138.33 | 1.08751x | [1.08257, 1.09237] |
| CPU 6 | 582.38 | 626.85 | 1119.14 | 1.07637x | [1.07115, 1.08192] |

The second matrix reaches 56.01% of the reference. Its only
initially low full-file row, `osdb` L19, independently retimes
at 1.04449x.

## Controls

| Expanded controls | Cases | Initial geometric mean | Initial estimates below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary staged, 1 MiB and 64 KiB | 48 | 1.04010x | 1 |
| Ordinary history output, full file | 24 | 0.98931x | 5 |
| Buffered staged, full file | 24 | 1.02200x | 4 |
| Buffered staged, 1 MiB and 64 KiB | 48 | 1.02288x | 0 |
| Buffered history output | 24 | 1.00284x | 1 |
| Resident linear and wrapped | 24 | 1.00117x | 1 |

The 12 initially low controls clear 0.98x in isolated retiming with
one exception on its first repeat. Ordinary history-output `sao`
L19 measures 0.97781x in that repeat while the reference moves to
0.97043x. A further physical-core repeat reaches 1.02408x
[1.01147, 1.03837]. The lowest final control is ordinary staged
`x-ray` 64 KiB L19 at 0.98344x [0.97911, 0.98757]. The interval
still crosses 0.98x. All estimates and rejected windows remain in
the archive.

## Correctness and replay

The ReleaseSafe Source suite passes 98/98 tests. Cross-target
validation passes 17/17 build steps and 254 native and i386 tests
combined. The WASI runner passes 127 tests. The pinned libzstd
differential passes 11/11 build steps. The full production gate
must run on the final integrated source before publication.

Run the archive replay from a checkout with the frozen timing
helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-ring-isolated-20261214
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
python3 "$vort_copy/report.py" | cmp - "$vort_epoch/aggregate.json"
```
