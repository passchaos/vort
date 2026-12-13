# Zstd dual-page Huffman with bounded history matches

The `e6b0291` candidate combines dual-page Huffman
and bounded short match copying on the production
codec sources. The branch starts at the
[`6f5fb21` standalone Huffman patch](../zstd-source-dual-page-main-20261214/README.md).
The reference Vort binary comes from stock `c501b58`.
Its source, build and tools trees still match main
at the time of the measurement.

The compressed block stays in staging while the two
entropy pages hold complete Huffman streams. Both
sequence kernels can write one bounded vector for a
short match from the initialized history prefix.
The candidate passes 130/130 Debug Source tests and
builds a ReleaseFast probe.

The matched case uses buffered history with two extra
history blocks, 64 KiB I/O and warmed decoders on
one thread of the i7-10700K, CPU 13. Both Vort
binaries use Zig 0.16.0 ReleaseFast for
`skylake+pku+sgx`. The pinned reference is libzstd
1.6.0. Every row uses four AB and four BA outer pairs,
the same frozen Silesia wire and the same retained
workspace capacities. Full plaintext, guards,
progress and callback byte counts are checked.

The six-wire geometric mean rises from 473.22 to
594.39 MiB/s, or 1.25606x [1.25141, 1.26079], and
reaches 77.19% of libzstd.

| Full-file wire | Candidate / stock Vort, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 2.10519x [2.09460, 2.11536] | 90.55% |
| `x-ray` L19 | 1.18982x [1.17458, 1.20563] | 82.43% |
| `sao` L3 | 1.10858x [1.10555, 1.11153] | 72.00% |
| `sao` L19 | 1.10021x [1.08685, 1.11237] | 77.70% |
| `ooffice` L3 | 1.10039x [1.09543, 1.10580] | 70.45% |
| `ooffice` L19 | 1.16814x [1.15428, 1.18240] | 71.91% |

For `x-ray` L3 the probes measure 329.50 and
693.66 MiB/s, with a co-timed libzstd ratio of
1.01829x. The full-file matrices, cross-lifecycle
controls and release gates remain outstanding.
[Paired estimates](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-combined-main-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
