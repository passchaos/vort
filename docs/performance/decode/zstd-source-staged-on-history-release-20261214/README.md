# Large staged Huffman blocks on the history-only source

Trial `7090197` ports double-page staged Huffman decoding
onto the independently tested history-only source
`be5118b`. Its stock probe has the same build inputs at
`6f5fb21`. The new build passes 131 Debug Source tests and
compiles a ReleaseFast probe. The rewind and fallback checks
cover short callback reads, insufficient pages, malformed
Huffman streams and surplus reverse sequence bytes.

The pairs share exact Silesia L3/L19 compressed bytes, warmed
independent staging, 64 KiB callbacks and one i7-10700K
thread. Both Vort probes use Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. The pinned comparison is libzstd 1.6.0.
All rows check complete output, canaries, progress and
retained workspace capacity.

| Buffered staged samples | Cases | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Pilot on CPU 2 | 6 | 359.91 | 437.12 | 1.21452x [1.20956, 1.21948] | 57.14% |
| Full file on CPU 11 | 24 | 641.96 | 672.01 | 1.04681x [1.04212, 1.05122] | 58.48% |

The full-file `x-ray` L3 row improves 85.36% to 72.85%
of libzstd. Its L19 row improves 28.51% to 50.60%.
Six initial full-file rows need an independent retime.
The lowest is `osdb` L3 at 0.95912x with co-timed
libzstd at 0.97796x. Full-file `ooffice` L19 measures
0.96570x with co-timed libzstd at 0.99374x. Its pilot
point is 0.96840x. The independent retimes clear
all 144 cross-lifecycle controls. Two buffered staged
rows remain below 0.98x. [Exact paired results](aggregate.json)
· [Cross-lifecycle controls and retimes](controls/README.md)

```sh
epoch=docs/performance/decode/zstd-source-staged-on-history-release-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
