# Cached word reads for Zstd Source decompression

Both probes start from Vort `7922137859405014d216e9d47eac8317b59fb5b1`
with the overlap-safe segmented history copy. The candidate also reads
a little-endian `usize` when the requested bits fit in one word and
that word is already initialized in the reverse reader's page.
The existing byte gather handles the page edge and wider spans.
Page admission, source callbacks and logical cursor rollback follow
the same rules. The patch adds parity checks for every bit width
and byte alignment with two page capacities.
[History-copy baseline](../zstd-history-copy-repeat-20261212/README.md)

## Results

Throughputs are equal-weight geometric means over fixed rows.
The intervals resample inner timing pairs within fixed AB and BA
child process pairs.

| Callback read and write limit | Rows | Baseline MiB/s | Candidate MiB/s | Throughput ratio | 95% interval | Weakest row |
| --- | ---: | ---: | ---: | ---: | --- | ---: |
| 64 KiB | 72 | 135.22 | 167.60 | **1.23948x** | [1.23653, 1.24236] | 1.13431x |
| 4 KiB | 12 | 152.82 | 189.14 | **1.23772x** | [1.23365, 1.24163] | 1.19195x |

The candidate reaches **13.53%** of the 1,238.39 MiB/s libzstd
1.6.0 measurement in the candidate's 64 KiB child processes.
The probe checks the output and destination guards throughout the
run. The decoder's callback counts, transferred bytes and retained
workspaces match across the two Vort binaries. The child peak RSS
receipts include both decoders, buffers, loaded libraries and validation.
The candidate passes 236 Source tests across native, x86 and WASI.
The libzstd Source-to-sink differential passes in ReleaseFast.
[Aggregate evidence](aggregate.json)

All eight fixed-path caller-buffer A/B control point estimates
exceed 0.98x. The weakest is `mozilla` 1 MiB L3 cold at
**0.99158x**, with interval [0.97418, 1.00823]. Its A/A calibration
is 0.99933x. Both caller-buffer probes have all 49 allocated ELF
sections at the same addresses with the same contents.
The development-host screen leaves dedicated-host adoption pending.

## Profiling

On the same frozen `mozilla` 1 MiB L19 input, the segmented-copy
baseline has self-cycle shares of 32.51% in the compressed-block
executor and 21.90% in the FSE state transition. After the word-read
change, the executor has 32.52%, `Reader.read` has 15.21% and
`memcpyFast` has 13.11%. Inlining changes symbol boundaries across
the builds. The diagnostic profiles include both codecs and
validation. The raw cycle samples and reports are archived.

## Sampling and replay

- The two ReleaseFast probes use Zig 0.16.0 for
  `x86_64-linux-gnu` with `skylake+pku+sgx`. Children run on logical
  CPU 15 of the i7-10700K, with the powersave governor and turbo enabled.
  The runner pauses the owned native test process group while measuring,
  checks it after every row and resumes it after each phase.
- The 64 KiB callback matrix uses 12 Silesia files at 64 KiB, 1 MiB and
  full length, each at L3 and L19. The 4 KiB matrix reuses 12 of those
  inputs. The fixed fixture manifest binds plaintext and compressed
  sizes and hashes. Both probes run through the same executable alias
  with two warmup and six measured inner pairs in each AB and BA order.
- The first 24 callback rows formed a pilot. Its 18 primary rows reached
  1.21880x with an interval above parity. All six 4 KiB controls cleared
  0.98x. The extension continued from that raw data without rerunning
  those rows. The additional 54 primary rows alone reach 1.24645x.
- Caller-buffer A/A and A/B runs alternate under a fixed executable
  path and argument vector. Each row uses six outer process pairs
  per comparison, plus six more on the historical weak row. Their
  percentile intervals resample outer pairs within order.

The archive preserves the full raw observations, runner and build
receipts, both patches and the profiles. Use the repository root
with the measured revision's `tools/decode` helpers for replay.

```sh
vort_epoch=docs/performance/decode/zstd-source-bit-reader-20261212
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_capture=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_capture"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_capture"
```

Replay validates the pilot summary, all 84 callback rows and the
eight caller-buffer controls directly from the recorded child reports.
