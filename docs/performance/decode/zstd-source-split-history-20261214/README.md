# Zstd buffered history with split Huffman pages

The buffered-history executor keeps compressed input in staging.
A four-stream block whose regenerated literals exceed the first
page decodes into two entropy pages, then executes sequences from
the original sequence wire. The history reservation stays
unpublished until the trial succeeds. Checked fallback uses the
same buffered compressed bytes.

The experiment starts from the oversized staged-Huffman candidate
`5edca0c`. The first trial `e4ebf2a` uses the exact same 64 KiB
entropy pages, input cap, history reservation and output cap.
Each child compares the same frozen Silesia L3/L19 wire against
pinned libzstd 1.6.0 using retained workspaces. Zig 0.16.0 builds both
Vort probes in ReleaseFast for `skylake+pku+sgx`. One i7-10700K
logical core executes each interleaved A/B child. Qualified
windows have at most 1% SMT sibling activity. The archive includes
the rejected window and all raw samples.

| 24 frozen full-file rows | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| CPU 7 | 790.16 | 803.08 | 1.01635x [1.01281, 1.02007] | 71.38% |
| CPU 13 | 798.55 | 812.09 | 1.01695x [1.01188, 1.02205] | 71.37% |

The `x-ray` L3 cliff rises from 377.91 to 640.02 MiB/s on CPU 7
(1.69357x [1.68386, 1.70311]) and from 382.17 to 651.10 MiB/s on
CPU 13 (1.70370x [1.69490, 1.71344]). Both trials deliver about 83.4%
of the co-timed reference's throughput. The input census identifies
53 of 66 blocks above one literal page. `sao` L3 has two such
blocks in the full-file lane. [Aggregate results](aggregate.json)

| Control below 0.98x in either campaign | CPU 7 | CPU 13 |
| --- | ---: | ---: |
| `ooffice` L19 | 0.97928x | 0.97953x |
| `reymont` L3 | 1.00362x | 0.95568x |
| `samba` L3 | 0.99690x | 0.97872x |
| `samba` L19 | 0.97488x | 1.00498x |
| `webster` L3 | 0.97164x | 0.99117x |
| `xml` L19 | 0.92554x | 0.98466x |

The `ooffice` L19 control misses 0.98x in both runs while its
co-timed libzstd level is within 0.25%. The first trial stays
experimental. Its compiled common fused history function expands
from 2,071 to 2,259 bytes. Defined Zstd text in the probe grows from
308,268 to 312,938 bytes. This motivates moving the split admission
into the buffered dispatcher and isolating the split executor.

## Validation and replay

The ReleaseSafe Source portability gate succeeds in 17/17 steps
with 260/260 native and i386 tests and the WASI runner passing.
The pinned Source/sink differential succeeds in 11/11 steps.
The new focused contract exercises linear and physically wrapped
history, exact split capacity, a one-byte-short fallback, a corrupt
sequence marker, source faults and early EOF, and partial sink retry.

```sh
epoch=docs/performance/decode/zstd-source-split-history-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
for lane in primary confirmation
do
    python3 "$copy/control-ab.py" --out-dir "$copy/$lane" --replay
done
python3 "$copy/aggregate.py" primary confirmation | cmp - "$epoch/aggregate.json"
```
