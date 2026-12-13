# Zstd staged matches with a bound history ring

Trial `16d3053` keeps a read-only view of the committed ring for
one dictionary-free staged block. A complete sequence page
and a nonempty power-of-two history window admit the view.
The crossing match uses a mask to locate the ring bytes.
A physically contiguous span needs one checked copy, and a
wrapped span still uses its two exact parts. The path keeps
the existing bounded 16-byte copy for an admitted short match.

The benchmark uses `f2b8c4d`, 24 frozen Silesia full-file L3/L19
wires, 64 KiB I/O limits, equal retained workspaces and pinned
libzstd 1.6.0. Both executables use Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. Twenty of the 24 advertised windows are
powers of two. The ordinary full matrix includes all four
non-power-of-two windows.

| One i7-10700K logical core | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| CPU 1 | 619.41 | 626.10 | 1.01080x [1.00755, 1.01412] | 56.42% |

The least favorable estimate is `sao` L3 at 0.98113x
with the reference at 0.96039x. L3 `dickens` reaches
1.02606x and `x-ray` reaches 0.99556x. Every absolute estimate
is above 0.98x. All rejected SMT windows are preserved.
The new loop is 2,696 bytes, compared with 3,000 bytes
for the generic history loop. The probe's total defined
Zstd text grows from 299,113 to 302,221 bytes.
[Full paired results](aggregate.json)

The Debug Source suite passes 98/98 tests. The new bytewise
oracle covers physical wrap, overlap after the ring seed,
invalid distances, small windows and exact output guards.
Qualified probes compare exact output, progress and callbacks.
The patch remains experimental.

## Cross-block copies and history writes

A separate instrumented build verifies the same full files and
captures counters during one ordinary decode before timing.
The history-binding counter covers every retained append.
Match counters cover the admitted ring view. The four wires
with non-power-of-two windows produce zero view matches.

The ring receives 422,084,112 bytes for 423,877,160 decoded bytes
(99.58%). Admitted cross-block matches account for 161 million
logical seed bytes. The view runs 9,428,658 bounded 16-byte
copies. Of these, 6,031,912 (63.97%) are for logical matches
of at most eight bytes. Only 1,394 moves would additionally
qualify if the fast path's readability and slack checks
shrunk to eight bytes. These counts support testing a shorter
move within the existing admission bounds.

| Full L3 wire | 16-byte copies | Logical length at most eight | History append / plaintext |
| --- | ---: | ---: | ---: |
| `dickens` | 559,251 | 59.70% | 99.02% |
| `sao` | 279,945 | 84.08% | 98.28% |
| `x-ray` | 224,942 | 99.52% | 99.18% |

The census build is for work accounting. The independently
built throughput candidate supplies the A/B results above.
[Per-wire census](ring-census.json)

## Replay

```sh
epoch=docs/performance/decode/zstd-source-staged-history-view-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/exact_reports.py" "$copy/primary" | cmp - "$copy/primary-exact.json"
python3 "$copy/aggregate.py" primary | cmp - "$epoch/aggregate.json"
python3 "$copy/ring-census.py" | cmp - "$epoch/ring-census.json"
```
