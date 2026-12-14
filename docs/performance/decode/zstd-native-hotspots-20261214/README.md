# Zstd caller-buffer hotspots on the weakest frozen rows

The `170c8b2` ReleaseFast probe decodes the same frozen wires
and loads the pinned libzstd 1.6.0 from the
[caller-buffer baseline](../zstd-native-baseline-20261214/README.md).
Each side checks decoded bytes and output guards. Sampling uses
`perf record -F 997 -e cycles:u --call-graph lbr` on logical
CPU 15 of the i7-10700K. The known whole-build groups are stopped
during sampling and resumed afterward.

| Frozen case | Sampled Vort code | Self period share |
| --- | --- | ---: |
| Cold `nci` 64 KiB L19, extended qualified run | `tryDecodeMediumSplitHuffmanSequencesNative` | 42.77% |
| Prepared `sao` full L3, two runs | `decodeFourStreamHuffmanReservoirNative` | 15.80–16.26% |
| Prepared `sao` full L3, two runs | `tryDecodeAllFseSplitWideHuffmanSequences` | 12.51–12.86% |
| Prepared `sao` full L3, two runs | `readModeSequence` | 7.90–8.98% |
| Prepared `x-ray` 64 KiB L3, two runs | `decodeFourStreamHuffmanReservoirNative` | 29.82–31.99% |

These periods include both decoders and probe validation. The
initial `nci` runs find the same medium executor at 37.55% and
38.81%. The extended qualified run records 1,017 local samples
in that symbol. The assembly places samples in both the forward
match-copy loop and the FSE/sequence setup around it. The first
extended run exceeds 1% SMT sibling activity and remains in
the archive. [Sampling qualification and hashes](samples.json)

The archive retains perf data, the reports and annotated assembly,
the exact probe and reference identities, commands, and raw
benchmark stdout. The executable and library are identified by
their existing paths and SHA-256 records in the manifest.

```sh
epoch=docs/performance/decode/zstd-native-hotspots-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
perf report --stdio --no-children --sort dso,symbol --percent-limit 0.3 \
  -i "$copy/nci-extended/zstd_nci_65536_19_cold-2/perf.data"
```
