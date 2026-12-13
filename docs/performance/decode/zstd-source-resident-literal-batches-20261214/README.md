# Zstd Source resident literals in eight-sequence batches

Trial `9ab6bb0` builds on `f2b8c4d` in the ordinary staged decoder.
It keeps up to eight FSE-produced sequence descriptors and
decodes their literals into 256 bytes of stack scratch when
their current Huffman stream and initialized page suffice.
The replay writes each literal run and match in wire order.
A late FSE error is reported after the valid prefix has gone
through the ordinary output checks. A missed resident copy
leaves the Huffman cursor ready for the checked path.

## Full-file screen

The paired build uses the same 24 frozen Silesia L3/L19 wires,
64 KiB callback caps, retained workspaces and libzstd 1.6.0.
Both probes use one i7-10700K thread, Zig 0.16.0 ReleaseFast and
`skylake+pku+sgx`. Four windows qualify on logical CPU 1
with its SMT sibling below 1% activity. Every paired report
verifies output bytes, guards, exact callbacks and capacities.

| Ordinary staged, 24 wires | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| CPU 1 | 640.68 | 473.05 | 0.73835x [0.73554, 0.74122] | 41.77% |

All 24 rows fall below 0.98x. On L3 the ratios are 0.62583x
for `dickens`, 0.82669x for `sao` and 0.82227x for `x-ray`.
Total defined Zstd text goes from 299,113 to 303,129 bytes,
including the 4,150-byte batch loop.
[Aggregate and exact low points](aggregate.json)

## Cycle sampling

Matched work on the three L3 inputs uses the same sampling
period. The profiled process includes reference decode,
callback adapters and verification. It records zero lost samples.

| Full L3 wire | Vort sequence samples | Checked literal samples | Vort memcpy samples | libzstd samples |
| --- | ---: | ---: | ---: | ---: |
| `dickens` | 4,640 → 8,445 | 527 → 147 | 749 → 811 | 3,067 → 3,007 |
| `sao` | 1,326 → 5,915 | 3,683 → 212 | 782 → 973 | 2,266 → 2,273 |
| `x-ray` | 2,390 → 7,050 | 4,341 → 735 | 749 → 1,013 | 2,990 → 2,971 |

The batch loop carries literal decode, descriptor and replay
work inside its own symbol. The sum of sequence and checked
literal samples increases in all three profiles. This
implementation stays experimental.

## Validation and replay

The Debug Source suite passes 98/98 tests. The focused
literal test uses a checked twin to verify a resident hit,
rollback on a short physical page, exact stream-end fallback,
and failure and retry while initializing the next stream.

```sh
epoch=docs/performance/decode/zstd-source-resident-literal-batches-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/exact_reports.py" "$copy/primary" | cmp - "$copy/primary-exact.json"
python3 "$copy/aggregate.py" primary | cmp - "$epoch/aggregate.json"
python3 "$copy/profile/summarize.py" | cmp - "$copy/profile/counts.json"
```
