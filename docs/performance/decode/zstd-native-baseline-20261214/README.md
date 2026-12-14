# Matched Zstd caller-buffer decode, December 14

The measured revision is `170c8b253781108e007f2b88034a3c97ad40e014`.
The probe reruns all 72 Zstd wires from the
[December 12 baseline](../current-baseline-20261212/README.md)
with the exact same compressed and decoded bytes and pinned
libzstd 1.6.0. Both sides write into caller buffers. Cold timing
uses `decodeFrameInto` and `ZSTD_decompress`. Prepared timing uses
a retained `NativeFrameDecoder` and `ZSTD_DCtx` on each side.

| Lifecycle | Rows | Vort MiB/s | libzstd MiB/s | Vort / libzstd | Weakest wire |
| --- | ---: | ---: | ---: | ---: | --- |
| Cold | 72 | 1,168.15 | 1,398.74 | 83.51% | `nci` 64 KiB L19 at 64.90% |
| Prepared | 72 | 1,201.57 | 1,404.56 | 85.55% | `sao` full L3 at 67.41% |

The 12 Silesia inputs each run as 64 KiB, 1 MiB, and full files
at producer levels 3 and 19. Every child checks decoded bytes
and buffer guards. Zig 0.16.0 ReleaseFast targets
`x86_64-linux-gnu`, `skylake+pku+sgx`. The matrix uses one thread
on logical CPU 15 of the i7-10700K. The launcher pauses two verified
build groups during the matrix and records their resumed state.
These are development-host observations.

Each child uses two warmup and six interleaved measured AB/BA
pairs. Batch sizes are 100, 20, and one decode per pair side
for the three input sizes. Each row selects the lowest combined
timed child out of three. Each row contributes equally to the
geometric mean. Paired intervals condition on the recorded corpus,
lifecycle, and selected children. Reported RSS includes both
decoders, loaded libraries, buffers, and validation.
[Exact aggregates](aggregate.json)

## Replay

The archive contains 432 raw child reports, all row commands
and sidecars, the exact frozen manifest and library identity,
and the build and isolation records. The replay checks both
public API lifecycles, validates the selected and unselected
children, and recomputes the full aggregates from their samples.

```sh
epoch=docs/performance/decode/zstd-native-baseline-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/replay.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
