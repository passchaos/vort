# Zstd Source resident single literals

The baseline is `0ad2eb3` and the accepted candidate is `689153a`.
The block executor consumes cached single-byte raw and Huffman literals
directly. A Huffman byte at an entropy stream's end uses the checked copy
to validate termination and, for a four-stream section, open the next
stream. Page misses fall through to the resumable copy.

The second candidate reuses the disjoint workspace proof established at
executor initialization. Staged copies report progress from the active
literal cursor's decoded counter. The checked literal entry point retains
its caller-provided destination, progress and page alias validation.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 314.26 | 335.63 | 1,238.46 | **1.06799x** | [1.06618, 1.06978] | 27.10% |
| 4 KiB | 12 | 350.22 | 369.30 | 1,360.32 | **1.05449x** | [1.05187, 1.05719] | 27.15% |

Full-file `x-ray` L19 rises from 112.87 to 141.57 MiB/s (1.25420x).
The 64 KiB `mr` 1 MiB L19 row rises from 219.40 to 265.49 MiB/s
(1.21005x). The widest remaining gap in the primary matrix is
`ooffice` 1 MiB L19 at 166.93 to 728.01 MiB/s (22.93%).
The smallest 4 KiB gain is full-file `xml` L19 at 1.01951x.

Full-file `dickens` L19 reads 0.95740x in the primary matrix. Its AB
order reads 0.91619x and its BA order reads 1.00047x. The same two AB
children give 0.94568x for the reference timing. An independent repeat
of four AB and four BA process pairs gives 1.03301x with a paired
interval of [1.01973, 1.04799]. Both measurements remain in the archive.

All eight caller-buffer controls clear 0.98x, with a minimum of 0.99627x
for cold Deflate `dickens` L6. The caller-buffer probes have byte-identical
allocated sections and load segments. The accepted Source probe's
`.text` shrinks from 748,905 to 748,169 bytes.
[Recomputed statistics](aggregate.json)

## Isolation and measurement scope

| Campaign | Source CPU and sibling | Source sibling busy | 64 KiB gain | 4 KiB gain | Caller-buffer phase |
| --- | --- | ---: | ---: | ---: | --- |
| Resident byte | 3 and 11 | 1.4111% | 1.04099x | 1.02089x | CPU 3, 2.5655% sibling busy |
| Disjoint staging | 7 and 15 | 1.1949% | 1.07291x | 1.05362x | CPU 7, 0.9685%, qualified |
| Source repeat | 5 and 13 | 1.0235% | 1.06541x | 1.05237x | Reuses CPU 7 phase |
| Source repeat | 1 and 9 | 0.8794% | 1.06799x | 1.05449x | Reuses CPU 7 phase |

The acceptance matrix uses the final Source phase and the previously
qualified CPU 7 caller-buffer phase. Both phases link to the same
baseline, accepted candidate, frozen manifest and library. The Source
phase repeats run only the 84 Source rows. Isolation is recomputed from
each phase's counters. Every phase uses the same 1% sibling busy limit
and records zero competing builds or tests. Idle scans and all raw
attempts are retained.

Zig 0.16.0 ReleaseFast targets `x86_64-linux-gnu` and
`skylake+pku+sgx` on the i7-10700K. Each timed child uses a single
thread, with the powersave governor and turbo enabled. The 12 Silesia
files cover 64 KiB, 1 MiB and full size with Zstd L3 and L19.
Each AB and BA child retains two warmups and six timing pairs. The
interval resamples pairs within the fixed process orders and corpus.

Each timed batch checks plaintext, exact consumption and output guards.
Replay also compares callback counts, physical input reads and retained
capacities. Peak RSS includes the reference, fixtures, validation
buffers and both decoder workspaces.

## Validation and profiling

Native, i386 and WASI Source and history suites pass 518 tests.
The targeted cases compare cached bytes, committed counts, bit positions
and page telemetry against the checked path. They cover empty or
poisoned pages, single and four-stream Huffman, and terminal corruption.
The post-rebase libzstd comparison includes 131,158 nonempty golden
truncation prefixes and both 128 MiB window cases.

The native library suite accounts for all 6,267 Zig test indexes.
Ten Debug workers record 6,263 passes and two skips. Two focused
ReleaseSafe runs pass the remaining Brotli resource tests. The
auxiliary native suites pass seven tests.
Post-rebase `zig build -j9 check check-wasm --summary all` passes 568
build steps and 238 tests.

The full-file `x-ray` L19 profiles on CPU 1 place
`Stream.copyNext` at 18.43% of sampled self cycles for the baseline.
In the accepted candidate, `copyLiteralRun` accounts for 7.37%,
`copyPendingMatch` for 9.99%, and `Binding.copyMatch` for 8.78%.
The samples include libzstd and output validation.

The archived `next-checksum` census verifies that all 72 frozen wires
end without a content checksum footer. The Source frame executor
currently scans every decoded block for XXH64. Seekable frames may
still require a seek-table checksum with a footer-free frame.

## Replay

Run from a Vort checkout with the recorded `tools/decode` helpers.
The archive contains both candidate patches, all timing samples,
fixture identities, profile captures, idle scans and verification logs.

```sh
vort_epoch=docs/performance/decode/zstd-source-single-literal-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
python3 "$vort_replay_dir/native-coverage.py" "$vort_replay_dir"
```

Build `build-zstd-source-sink-compare build-decode-compare` on each
revision to repeat measurement. Put the binaries in `base/bin` and
`candidate/bin` beside the archived measurement scripts. Run from the
checkout with the live frozen fixture manifest.

```sh
PYTHONDONTWRITEBYTECODE=1 taskset -c 0 python3 "$vort_measurement/measure.py" \
  --manifest "$vort_frozen_manifest" --cpu 1 --source-only
```
