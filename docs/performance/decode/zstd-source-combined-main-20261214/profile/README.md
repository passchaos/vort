# Bounded history copy profiles on production codec sources

The `6f5fb21` dual-page probe and `e6b0291` combined
probe decode the same buffered-history wire on CPU 7,
with SMT sibling 15. Both use warmed workspaces and
the same pinned libzstd 1.6.0 comparator. Perf samples
userspace cycles every 160,001 events with LBR
call graphs. Both decoders, the source and sink
adapters, and validation contribute to the sampled
process.

| Full-file L3 wire | Whole-process samples in sequence `memcpy` before | Share after |
| --- | ---: | ---: |
| `sao` | 7.55% | 1.30% |
| `ooffice` | 8.72% | 1.67% |

The percentages count process-wide samples in
`compiler_rt.memcpy.memcpyFast` attributed to the
fused history sequence executors. Five of six windows
qualify. The combined `x-ray` L3 window exceeds 1%
SMT-sibling activity. The archive retains it alongside the
qualified observations. [Caller samples](memcpy.json) · [Qualification and symbols](summary.json)

```sh
epoch=docs/performance/decode/zstd-source-combined-main-20261214/profile
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/verify-match-profile.py" | cmp - "$epoch/summary.json"
python3 "$copy/summarize-memcpy-callers.py" "$copy/match-profile" | cmp - "$epoch/memcpy.json"
```
