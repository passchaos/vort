# Bounded vector copies for buffered Zstd staging

Trial `42726f5` extends the 16-byte bounded prefix-match copy
to the independent staged output loop in `e6b0291`. The
destination must have 16 bytes before the admitted block
ceiling, the match is at most 16 bytes, and its distance is
at least 16. Exact copies handle the remaining cases.

The six full-file Silesia wires use buffered callback input,
independent output staging, 64 KiB I/O caps, and warmed
workspaces with no extra history blocks. The probes use
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`. One i7-10700K
thread runs on CPU 6, then CPU 5 for the remaining rows. Each
row has four AB and four BA outer pairs against the identical
compressed bytes. The reference is pinned libzstd 1.6.0.

| Wire | Baseline MiB/s | Trial MiB/s | Trial / baseline | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| `x-ray` L3 | 296.40 | 296.77 | 1.00126x | 38.12% |
| `x-ray` L19 | 239.44 | 241.63 | 1.00913x | 40.99% |
| `sao` L3 | 492.67 | 500.85 | 1.01660x | 58.29% |
| `sao` L19 | 377.48 | 375.76 | 0.99544x | 46.45% |
| `ooffice` L3 | 414.15 | 420.71 | 1.01584x | 46.09% |
| `ooffice` L19 | 384.31 | 414.03 | 1.07734x | 57.62% |

The geometric mean is 1.01892x [1.01470, 1.02309] and
47.33% of libzstd. The trial stays below the 3% adoption
threshold. The `x-ray` L3 result prioritizes admission of
large Huffman blocks into fused staged execution.
[Paired estimates](aggregate.json)

The 131-test Debug Source gate and ReleaseFast probe build
pass. Pinned libzstd accepts the distance-16 fixture and
rejects the variant with a surplus reverse sequence byte.
Its result, the source patch, and both qualified and
rejected timing windows are in the archive.

```sh
epoch=docs/performance/decode/zstd-source-buffered-stage-vector-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
