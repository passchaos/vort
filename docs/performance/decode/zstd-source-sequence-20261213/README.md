# Zstd Source sequence table binding

The baseline is `12857f4` and the candidate is `b14750e`. The Source
cursor binds three FSE symbol views after validating the marker and
initial states. A sequence decoded entirely inside the initialized page
commits its FSE states, repeat offsets and bit position after validation.
The paged path keeps the cursor checkpoint and candidate state for source
failures. Blocks with RLE tables use the paged path.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 261.65 | 316.68 | 1,250.83 | **1.21031x** | [1.20834, 1.21213] | 25.32% |
| 4 KiB | 12 | 294.74 | 351.28 | 1,364.69 | **1.19181x** | [1.18667, 1.19706] | 25.74% |

With 64 KiB callback caps, `mr` 1 MiB L19 rises from 182.38 to 222.55
MiB/s, a 1.22022x gain. `x-ray` 1 MiB L19 gains 1.24217x.
The widest gap to libzstd is full-file `x-ray` L19, at 114.55
against 585.80 MiB/s. The smallest primary gain is `x-ray` 64 KiB L3
at 1.05858x. Its independent repeat with four AB and four BA process
pairs reaches 1.06838x with a paired interval of [1.06453, 1.07264].
The smallest 4 KiB gain is `xml` 64 KiB L19 at 1.10662x.

All eight caller-buffer controls clear 0.98x. The lowest point estimate
is cold Zstd `nci` 64 KiB L19 at 0.98737x. The two caller-buffer
executables match across program headers, all 49 allocated sections and
all load segment bytes. The Source probe's `.text` drops from 749,273
to 748,905 bytes. [Recomputed statistics](aggregate.json)

## Isolation and scope

| Campaign | CPU and SMT sibling | Sibling busy | 64 KiB gain | 4 KiB gain | Isolation gate |
| --- | --- | ---: | ---: | ---: | --- |
| Initial | 15 and 7 | 1.4658% | 1.20474x | 1.19304x | Exceeded limit |
| Repeat | 15 and 7 | 1.6735% | 1.20417x | 1.19386x | Exceeded limit |
| Alternate | 3 and 11 | 0.7426% | 1.21031x | 1.19181x | Passed |

A 20-second host sample informed the switch to CPU 3 on the same
i7-10700K. The alternate run pins the observation process to CPU 0.
Each complete campaign retains 98 isolation checkpoints and observes
zero competing builds or tests. All three campaigns use byte-identical
probes and the same frozen corpus and library digest.

- Zig 0.16.0 ReleaseFast builds `x86_64-linux-gnu` for
  `skylake+pku+sgx`. Turbo is enabled with the powersave governor.
  The timed child uses one thread on its nominated CPU.
- Both builds decode the same 12 frozen Silesia files at 64 KiB,
  1 MiB and full size with Zstd L3 and L19. Each AB and BA child
  retains two warmups and six timing pairs. The interval resamples
  pairs within the fixed process order and corpus.
- The timed batches check plaintext, guard bytes and exact consumption.
  Replay compares physical input reads, callback counts and retained
  capacities. Process RSS includes the reference decoder, validation
  buffers and fixtures.

## Validation and profiling

Native, i386 and actual WASI Source/history suites pass 518 tests.
The resident malformed repeat test covers steady and final sequences
and checks error priority, exact rollback and zero refill calls.
The post-rebase libzstd comparison covers upstream goldens, 131,158
nonempty truncated prefixes and two 128 MiB window cases.

The native library suite accounts for all 6,267 Zig test indexes.
Ten Debug workers record 6,263 passes and two skips. The two remaining
Brotli resource cases pass their allocation-failure sweeps in focused
ReleaseSafe runs. The two auxiliary native suites pass seven tests.
Post-rebase `zig build -j9 check check-wasm --summary all` passes
568 build steps and 238 tests.

CPU 15 profiles on the same benchmark executable place the compressed
block executor at 39.45% of sampled self cycles before the change and
31.61% after it on `mr` 1 MiB L19. In the candidate, literal copying
and decoding account for 20.92%, and the match-copy wrapper and history
copy account for 8.39% and 6.61%. The samples also include libzstd and
validation code.

On the frozen full-file `x-ray` L19 wire, 941,831 of 974,775 nonempty
Huffman literal runs contain one byte. The reference-derived histogram
also identifies 461,488 single-byte runs in raw literal sections. Only
236 adjacent Huffman pairs in multi-byte runs fit an 11-bit lookup,
including pairs that may cross the Huffman segment boundary. The
`next-xray` directory in the archive reproduces the result from the
pinned FSE tables and verifies every reference output byte.

## Replay

Run from a Vort checkout with the recorded `tools/decode` helpers.
The archive contains all three campaigns, the weak-row repeat, binary
and fixture identities, CPU profiles, the applied patch and validation
logs.

```sh
vort_epoch=docs/performance/decode/zstd-source-sequence-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
python3 "$vort_replay_dir/native-coverage.py" "$vort_replay_dir"
```

To measure again, build `build-zstd-source-sink-compare build-decode-compare`
on both revisions with the recorded target flags. Put the binaries in
`base/bin` and `candidate/bin` below a fresh measurement directory.
Copy the measurement scripts from the archived `alternate` directory
into that directory and run the driver from the checkout.

```sh
PYTHONDONTWRITEBYTECODE=1 taskset -c 0 python3 "$vort_measurement/measure.py" \
  --manifest "$vort_frozen_manifest" --cpu 3
```
