# Zstd native medium split Huffman terminal sequence

The trial separates the terminal sequence from the grouped
FSE loop of the native medium split-Huffman executor. The
ordinary loop always advances all three FSE states. The
terminal sequence reads exact fields and validates the
reverse bitstream end before resolving and copying output.

The matched `170c8b2` production-equivalent probe and the
trial use the [current caller-buffer matrix](../zstd-native-baseline-20261214/README.md)
fixtures and pinned libzstd 1.6.0. Zig 0.16.0 ReleaseFast
targets `skylake+pku+sgx`. Both probes use one i7-10700K
thread. Each row has four AB and four BA outer pairs and
validates both implementations' output and buffer guards.

| Row | Initial trial / baseline | Qualified repeat | Repeat co-timed libzstd |
| --- | ---: | ---: | ---: |
| `nci` 64 KiB L19 cold | 1.04239x | 1.03694x, CPU 2 | 0.96237x |
| `nci` 64 KiB L19 prepared | 1.02414x | 1.03074x, CPU 2 | 1.00190x |
| `dickens` 64 KiB L19 cold | 1.00960x | 0.94176x, CPU 13 | 0.99778x |

The CPU 15 run leaves four of twelve rows above 1% SMT
sibling activity. Five rows receive repeats, including the
cold `nci` target. The first repeat on CPU 6 has no qualified
rows. Subsequent repeats leave twelve qualified estimates.
Cold throughput across the six qualified cold rows is
0.99487x. Prepared throughput across its six rows is 1.00409x.
The baseline strength and the paired comparator movement
are preserved for each row. The trial stays experimental.
[Validated pairs](aggregate.json)

The ReleaseSafe filter passes 13/13 tests. The split Huffman
oracle accepts the valid frame, reports `OutputTooSmall` on a
short output slice, and reports `CorruptFrame` on an extra low
reverse-stream byte. The exact valid partial prefix and guard
bytes are checked. The ReleaseFast probe build succeeds.

```sh
epoch=docs/performance/decode/zstd-native-medium-terminal-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/replay.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
