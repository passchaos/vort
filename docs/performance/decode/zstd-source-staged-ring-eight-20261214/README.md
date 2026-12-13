# Zstd Source eight-byte ring matches and history reservation model

Trial `6bd3443` starts from the
[bound history ring](../zstd-source-staged-history-view-20261214/README.md).
It uses an eight-byte move for a logical match of at most eight
bytes inside the existing 16-byte admission checks. Exact match
bytes and overlap semantics stay in the ordinary staged loop.
The recorded census identifies 6,031,912 such matches.
The narrower instructions move 48,255,296 fewer explicit bytes
in each direction across one decode of the 24-file corpus.

## Throughput

Both candidates use Zig 0.16.0 ReleaseFast, `skylake+pku+sgx`,
one i7-10700K thread, frozen Silesia wires, 64 KiB I/O and
pinned libzstd 1.6.0. The independent six-row comparison pairs
the 8-byte and 16-byte variants with four AB and four BA outer
child pairs per row. Input, exact output, callback calls and
retained workspace sizes are verified across each pairing.

| Eight-byte candidate comparison | Rows | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 14, against `f2b8c4d` | 24 | 640.89 | 629.16 | 0.98170x [0.97617, 0.98737] | 55.82% |
| CPU 5, against `16d3053` | 6 | 507.48 | 495.29 | 0.97599x [0.97189, 0.98010] | 52.60% |

In the direct comparison the reference ratio is 1.00053x.
Three of six point estimates are below 0.98x. `dickens`
L19 is 0.94099x. The candidate remains experimental.
Debug Source passes 98/98 tests, including exact physical
stores at lengths three, eight and nine and a later
overlapping match inside the same block.
[All paired estimates](aggregate.json)

## Geometry for eliminating the retained append

The pinned libzstd bufferless decoder returns the decoded size
of every block and matches the frozen plaintext SHA-256 on
all 24 inputs. Twenty advertised windows are divisible by the
maximum block size. Only six whole files have that alignment
and full-size nonterminal blocks, covering 32.75% of decoded
bytes. An aligned prefix before the first short nonterminal
block covers 34.64%. Fixed-size per-block slots therefore
cover a minority of this workload.

The recorded model treats the current history buffer and
staging buffer as two spans of one virtual circular region.
The live suffix has at most the window's size. The next
maximum-block reservation fits in the remaining region. The
model checks disjoint live and reserved ranges on 71,995
synthetic states and reproduces the measured block lengths
of all 24 full files. Among 7,153 blocks, 309 maximum-block
reservations cross a physical seam (4.32%) and 93 actual
outputs would cross it (1.30%, or 2.16% of plaintext).
A decoder implementation would need split output and match
handling, plus checks for rollback and sink publication.

## Replay

```sh
epoch=docs/performance/decode/zstd-source-staged-ring-eight-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/stability-ab.py" --out-dir "$copy/stability" --replay
for lane in primary stability
do
    python3 "$copy/exact_reports.py" "$copy/$lane" | cmp - "$copy/$lane-exact.json"
done
python3 "$copy/aggregate.py" primary stability | cmp - "$epoch/aggregate.json"
python3 "$copy/segmented-ring-model.py" | cmp - "$copy/segmented-ring-model.json"
```

With the recorded library and input paths available, run
`python3 "$copy/history-slot-census.py" | cmp - "$copy/history-slot-census.json"`.
