# Current-source repeat of Zstd segmented history copy

Both probes use Vort `7922137859405014d216e9d47eac8317b59fb5b1` and Vail
`43fb07b44d5b517cafc4f574c333fda9aafbe36d`. The candidate applies the
overlap-safe segmented copy from the earlier experiment. The bytewise
history model is already in the base revision. On the candidate, its
41-test gate and the 234-test Source suite pass. The Source-to-sink
libzstd differential passes as well.
[Original experiment](../zstd-history-copy-20261212/README.md)

## Results

Throughputs are equal-weight geometric means over the fixed rows. The
callback intervals resample inner timing pairs within the measured,
fixed-order child process pairs.

| Callback matrix | Rows | Baseline MiB/s | Candidate MiB/s | Throughput ratio | 95% interval | Weakest row |
| --- | ---: | ---: | ---: | ---: | --- | ---: |
| 64 KiB read and write | 72 | 97.96 | 135.41 | **1.38232x** | [1.38029, 1.38450] | 1.03209x |
| 4 KiB read and write | 12 | 109.93 | 153.25 | **1.39411x** | [1.38964, 1.39851] | 1.08740x |

The candidate reaches **10.92%** of libzstd 1.6.0 on the 64 KiB matrix.
The reference measures 1,239.52 MiB/s in the candidate's child processes.
The callback byte counts, call counts and retained workspace capacities
match between Vort binaries. The archive includes whole-child peak RSS,
covering both codec implementations, loaded libraries, buffers and
validation. Retained workspace values describe caller-owned capacities.
[Aggregate evidence](aggregate.json)

All eight A/B caller-buffer control point estimates exceed 0.98x. The
historical weak row, `mozilla` 1 MiB L3 cold, measures **0.99690x**
with a 95% interval of [0.98937, 1.00424]. Its A/A calibration measures
0.98627x with interval [0.97128, 1.00140]. The weakest current A/B
control is Brotli `samba` full q11 at **0.98830x**, with interval
[0.96874, 1.00709]. The two caller-buffer executables have identical
program headers and all 49 allocated sections at the same addresses.
The only differences in their loadable bytes are the two bytes of
`e_shoff` at file offsets 40 and 41.

These are development-host screening results. Production adoption
awaits dedicated-host evidence. The fixed-path repeat narrows the
uncertainty on the historical cold row, and the weakest current
control's interval still crosses 0.98x.

## Sampling

- The frozen Silesia manifest supplies 12 inputs at 64 KiB, 1 MiB and
  full size, with Zstd L3 and L19. Both sides decode the same bytes.
  The archive records every plaintext and encoded size and hash.
  The 4 KiB callback matrix repeats 12 of those conditions.
- Each callback row uses an AB and BA outer order with two warmups
  and six measured inner pairs per child. Vort calls
  `ZstdSourceSinkDecoder.init+pump` on retained workspaces. libzstd
  resets the session and calls `ZSTD_decompressStream` with the same
  callback limits. Each measured batch checks plaintext and guards.
- The eight caller-buffer controls use libdeflate 1.26, libzstd 1.6.0
  and libbrotli 1.2.0. A/A and A/B use the same executable alias,
  arguments and working directory. The alias is switched while no
  probe is running, and provenance binds the binary that ran. The
  six independent process pairs per comparison are balanced between
  AB and BA. The historical `mozilla` cold row uses 12. Intervals
  resample outer process pairs within order, using every child.
- Zig 0.16.0 builds the probes in ReleaseFast for
  `x86_64-linux-gnu` with `skylake+pku+sgx`. Each child uses one
  thread on logical CPU 15 of the i7-10700K, with the powersave
  governor and turbo enabled. Across the measured session the SMT
  sibling CPU 7 was busy for 0.56% of recorded CPU ticks. The owned
  native test group was paused before timing, verified across all
  96 isolation checkpoints and resumed after both runs.

## Replay

The archive retains every process report, commands, fixture identity,
build receipt, candidate patch and isolation receipt. It contains raw
timings and provenance metadata. Run the following from the repository
root with the measured revision's `tools/decode` helpers available.

```sh
vort_epoch=docs/performance/decode/zstd-history-copy-repeat-20261212
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_archive=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_archive"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_archive"
```

The replay checks the 84 callback rows and all 216 caller-buffer
children, then rebuilds both summaries from raw timing data.
