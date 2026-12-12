# Segmented Zstd history copy experiment

The baseline is `9a84ce9`. The candidate splits each match at the visible
dictionary, ring and current-output boundaries. It uses a bounded slice
copy for the dictionary, the existing wrapping ring copy for retained
history, and the exact `match_copy.append` loop for contiguous output and
forward overlap. The original distance and limit checks run before any
copy. If ordinary incremental output overlaps the copied dictionary
slice, the candidate uses the original forward byte order. This follows
libzstd's separation of the external dictionary and current output while
keeping Vort's caller-owned ring.
[Upstream dictionary crossing](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L936)

## Results and adoption

| Candidate | 64 KiB callback throughput | 4 KiB controls | Weakest caller-buffer control |
| --- | ---: | ---: | ---: |
| Initial segmented copy | 1.40560x | 1.41372x | 0.99186x |
| Segmented copy preserving dictionary overlap | **1.38623x** | **1.40042x** | **0.97628x** |

The overlap-safe candidate's fixed-row interval is [1.38445, 1.38799].
Its 64 KiB throughput rises from **95.48 to 132.36 MiB/s** across the
72 rows, reaching **10.75%** of the 1,231.26 MiB/s libzstd result measured
in those candidate children. The weakest primary row is 1.02133x and the
weakest 4 KiB control is 1.08150x. All recorded callback counts, transferred
bytes and retained capacities match between Vort versions.

The `mozilla` 1 MiB L3 cold caller-buffer control measured 0.97628x in the
second matrix and 0.96330x in four added pairs. Combining those with the
initial two pairs gives 0.97667x. The one-shot binaries have identical
bytes and addresses for all 49 allocated ELF sections. The control
measurements vary with identical loaded code and data and leave the
0.98x gate unresolved. The main branch carries the independent regression
model. The candidate patch and full results are available for the
dedicated-host repeat. [Aggregate and confirmation](aggregate.json)

## Correctness

An independent linear byte model checks visible history, including the
dictionary phase-out at the window edge. Its cases cover physical ring
wrap, current-step bytes, crossings between all segments, long copies at
small distances, exact-capacity writes, zero-length requests, wide counts,
and unchanged output and position on errors. The dictionary-alias cases
check overlap in both directions.

The candidate passed the source suite on native, 32-bit x86 and
wasm32-WASI, the incremental history and stream-counter tests, and the
libzstd 1.6.0 bidirectional source-to-sink check with frame-internal retries
and checksum rejection. The comparison probe checks identical plaintext
and destination guards for both binaries.

## Measurement

The primary matrix uses all 72 frozen Zstd Silesia frames with a 64 KiB
read and write cap. The 12 controls at 4 KiB use four named inputs across
all three sizes, alternating L3 and L19. Each row runs an AB and BA
process pair with six measured inner pairs and two warmups per process.
The eight caller-buffer controls cover all three codecs.

The callback probes are built with Zig 0.16.0 ReleaseFast for
`x86_64-linux-gnu`, `skylake+pku+sgx`, and measured on logical CPU 15 of
the i7-10700K. Both use the same libzstd 1.6.0 binary, wire and callback
limits for each comparison. The isolated development-host run suspends
the known compile and test groups during timing, checks their CPU
counters per row, and resumes them at completion. Confidence intervals
resample the observed children within each outer order.

The throughput thresholds are a primary improvement of at least 3%,
an interval above parity, and a floor of 0.98x for control rows.
The repository's performance merge gate additionally calls for
dedicated-host evidence.

## Reproduce and replay

The archive contains `initial`, `alias-safe` and `confirm` run directories.
Each measured candidate directory contains its source patch against
`9a84ce9`, the accompanying test file, the commands, raw child data and logs.
The overlap-safe executable comparison records hashes, addresses and sizes
for the allocated caller-buffer ELF sections.

```sh
epoch=docs/performance/decode/zstd-history-copy-20261212
(cd "$epoch" && sha256sum -c SHA256SUMS)
tar -xJf "$epoch/raw.tar.xz" -C "$archive_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" "$archive_dir/initial"
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" "$archive_dir/alias-safe" "$archive_dir/confirm"
```

For a fresh candidate build, apply `alias-safe/candidate.patch` to a
`9a84ce9` worktree and place the archived test in `src/zstd/decode`.
Use `zig build -j2 test-zstd -Dzstd-test-filter='history workspace'`
for the model and `zig build -j2 check-zstd-source-reverse` for
native, x86 and WASI integration. Build the two probes with
`build-zstd-source-sink-compare build-decode-compare` and the target
settings above. The archived `measurement-commands.json` gives the probe
and frozen-manifest arguments for a new run.
