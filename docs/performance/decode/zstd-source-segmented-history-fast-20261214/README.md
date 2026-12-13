# Zstd Source segmented history with bounded short copies

Trial `0866f6c` specializes the common whole-page sequence loop
when the physical output reservation is contiguous. Literal runs
then write directly to its slice. Short matches use a bounded
16-byte store when source and destination are each contiguous
for 16 bytes and the admitted block has that output slack.
Overlap and seam cases keep their exact copy paths.

The paired comparison uses `f2b8c4d`, ordinary callbacks, history
output on, zero extra history blocks and equal history, staging
and entropy allocations. Decoder state grows by 72 bytes.
Both probes use the same frozen Silesia L3/L19 streams, 64 KiB
I/O caps, one i7-10700K thread and pinned libzstd 1.6.0.
The ReleaseFast compiler is Zig 0.16.0 targeting
`skylake+pku+sgx`.

| Campaign | Wires | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| CPU 4, no extra history | 24 | 648.58 | 664.93 | 1.02522x [1.01966, 1.03083] | 57.86% |

The segment-admitted 20 rows average 1.02811x.
The weakest of all 24 is `x-ray` L19 at 0.97728x,
with its co-timed reference at 0.97053x. The group
reference ratio is 1.00968x. The full-matrix estimate
is below the 3% adoption target. The
[initial segmented executor](../zstd-source-segmented-history-20261214/README.md)
measured 0.81684x using an independent paired campaign.

The Debug Source suite passes 103/103 with new vector guards.
Paired probes verify exact output, guards and capacity. Read
calls and bytes match. Across the same 24 wires the sink
receives 78 additional calls and the same total bytes.

## Replay

```sh
epoch=docs/performance/decode/zstd-source-segmented-history-fast-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/control-ab.py" --out-dir "$copy/primary" --replay
python3 "$copy/lease-counters.py" "$copy/primary" | cmp - "$copy/primary-leases.json"
python3 "$copy/aggregate.py" primary | cmp - "$epoch/aggregate.json"
```
