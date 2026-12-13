# Zstd bounded copies in fused history match loops

The `7699110` trial uses a single 16-byte move for a match of
up to 16 bytes when the source is at least 16 bytes back in
the initialized prefix and the destination vector fits the
block and frame ceiling. It shares this rule between the
contiguous-literal and dual-page sequence loops. The checked
copy handles overlapping and short-reservation cases. The
existing wrap handler supplies prior-run matches.

The baseline is the `1160229` dual-page Huffman build.
Both probes use buffered history output with two extra
blocks, 64 KiB I/O and warmed decoders. CPU 12 of the
i7-10700K runs one thread. Both probes use Zig 0.16.0
ReleaseFast for `skylake+pku+sgx`. The pinned reference is
libzstd 1.6.0. The six complete Silesia wires each use four
AB and four BA outer pairs and verify full plaintext,
guards, progress and retained workspace sizes.

The geometric mean rises from 537.28 to 593.23 MiB/s
or 1.10415x [1.09897, 1.10936], reaching 77.37% of
libzstd in the matched group.

| Full-file wire | Candidate / baseline, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 1.07356x [1.06829, 1.07854] | 90.62% |
| `x-ray` L19 | 1.15224x [1.13507, 1.16864] | 83.25% |
| `sao` L3 | 1.08091x [1.07485, 1.08772] | 71.41% |
| `sao` L19 | 1.10582x [1.09043, 1.12190] | 78.39% |
| `ooffice` L3 | 1.08180x [1.06222, 1.09769] | 70.38% |
| `ooffice` L19 | 1.13284x [1.12158, 1.14403] | 72.14% |

The native Debug Source gate passes 137/137 tests and the
ReleaseFast probe build completes. The new boundary check
verifies a full vector inside the reservation, exact stores
at the ceiling and short-distance overlap. The full buffered
and resident matrices and the cross-lifecycle controls remain
in progress. [Per-wire measurements](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-fused-bounded-match-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
