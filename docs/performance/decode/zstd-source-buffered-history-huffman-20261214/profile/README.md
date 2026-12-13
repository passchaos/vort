# Zstd buffered history hardware profiles

The integrated `8adb268` and dual-page `1160229` builds use
the same frozen input, workspaces and pinned libzstd 1.6.0 as the
[throughput experiment](../README.md). The measurements use CPU
15 with SMT sibling 7. Both builds use Zig 0.16.0 ReleaseFast
with `skylake+pku+sgx`. The probe checks decoded output, guards
and progress against the original bytes.

Perf samples userspace cycles every 160,001 events with LBR
call graphs. Each run covers two warmups and six sample rounds
of eight decode pairs. The archived scope includes both
decoders, the adapters and validation. Twenty of 24 runs
qualify. The four rejected runs exceed 1% sibling activity.
All 24 retain their raw samples and symbol reports.

| Buffered history and original L3 wire | Integrated Huffman and literal samples | Dual-page Huffman and literal samples | Integrated sequence and match samples | Dual-page sequence and match samples |
| --- | ---: | ---: | ---: | ---: |
| `x-ray` | 4,037 | 1,165 | 1,970 | 1,912 |
| `sao` | 1,293 | 1,252 | 1,320 | 1,289 |
| `ooffice` | 563 | 542 | 1,741 | 1,764 |

The leading `x-ray` baseline symbol is the paged
`copyNextDisjoint` literal operation at 3,792 samples.
The new build instead samples `decodeResidentSplit` at 954.
The two sequence executors remain significant after the
Huffman path changes.

In the dual-page L3 probes, the LBR branches from
`compiler_rt.memcpy.memcpyFast` to the fused sequence executors
account for 7.70% of the sampled `x-ray` process, 7.32% of
`sao` and 8.66% of `ooffice`. Branches to compressed-block
preparation account for 0.61%, 3.81% and 1.52%, respectively.
These percentages use the complete paired process as the
denominator. The raw call graphs retain the separate source,
sink and preparation callers. [Replayed profile summary](summary.json)

The offline replay rebuilds the symbol categories and qualification
from the archived reports, verifies the probe receipts, and checks
the frozen wire and executable identities.

```sh
epoch=docs/performance/decode/zstd-source-buffered-history-huffman-20261214/profile
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/verify-gap-profile.py" | cmp - "$epoch/summary.json"
```
