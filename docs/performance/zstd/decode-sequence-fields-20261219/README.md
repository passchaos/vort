# Zstd sequence field extraction experiments, 2026-12-19

Two independent patches were tested against Vort `49dffef35936fbf3cae577b59e3ef9eb067a9974`. Each candidate passed all 144 public decode checks. Each qualified **0 of 6** throughput rows on the shared development host. The evidence supports retaining the baseline.

| Candidate | Retired instructions, candidate / baseline¹ | Qualified children / attempts | Complete throughput rows |
| --- | ---: | ---: | ---: |
| Raw low fields | 0.99713 (−0.29%) | 14 / 347 | 0 / 6 |
| Top transition field | 0.98877 (−1.12%) | 1 / 100 | 0 / 6 |

¹ Geometric mean over the six prepared conditions chosen for each patch. The rows differ between the experiments. Each ratio compares a candidate to the same baseline on its own row.

The **Raw low fields** patch changes the grouped branch of `decodeAllFseRawSequences`. It reads the high offset extra directly, right-aligns the word once, and extracts match, literal and joined transition fields by their positions. The width-combination oracle passed on x86-64 and x86. The filtered ReleaseSafe large Raw all-FSE streaming suite passed 13/13.

The **top transition field** patch removes the final mask from the high literal-length state delta in `sequence_transition_group.split`. The grouped read and scalar repack each bound the input to the combined transition width. A debug assertion records that bound. The transition module passed 17/17 tests on each of x86-64 and x86.

## Retired instructions per public decode

| Frozen Silesia input | Producer level | Raw low fields / baseline | Top field / baseline |
| --- | ---: | ---: | ---: |
| Mozilla, 1 MiB | 19 | 0.99119 | 0.99561 |
| Mozilla, 1 MiB | 3 | 0.99844 | — |
| x-ray, 1 MiB | 19 | 0.99341 | — |
| x-ray, 1 MiB | 3 | 1.00002 | — |
| Samba, 1 MiB | 19 | 0.99975 | 0.98814 |
| Dickens, 1 MiB | 3 | 0.99999 | 0.98154 |
| XML, 1 MiB | 19 | — | 0.98536 |
| SAO, 1 MiB | 3 | — | 0.98818 |
| NCI, 64 KiB | 19 | — | 0.99388 |

The PMU driver pinned four children per row to CPU 3 in baseline, candidate, candidate, baseline order. Children ran two warmup pairs and six measured pairs, with 12 decodes per batch for 1 MiB and 200 for 64 KiB. The calling-thread counter group covered the Vort userspace decode batch and its count/mix bookkeeping. The verifier checks equal running/enabled time and recomputes medians across pairs, then across children within each role. PMU wall times, cycles and reference-relative timings are ineligible for throughput conclusions on this noisy host.

## Throughput qualification

A separate wall-time screen required four qualified children in the same role order, on one logical CPU in one visit. The CPU-time/wall-time minimum was 0.95, the maximum/minimum duration limit was 1.20 separately for Vort and libzstd, and the SMT sibling busy limit was 1%. Each child used six measured pairs and two warmup pairs, with 12 decodes per 1 MiB batch and 100 per 64 KiB batch. Each position allowed eight attempts.

The Raw screen tried CPUs 3 and 11, then resumed with the order 6, 14, 3, 11. The top-field screen tried CPUs 6 and 14. The SMT pairs were 3/11 and 6/14. Sibling activity exceeded the limit in 333 of 347 Raw attempts and 99 of 100 top-field attempts. The other thresholds also rejected children, with overlapping causes. Neither candidate produced a complete window. A throughput estimate, confidence interval or reference ranking would require qualified timing samples.

## Wire, API and build identities

Each patch decoded the same 72 frozen upstream wires in cold and prepared lifecycles. The 12 Silesia files contributed 64 KiB prefixes, 1 MiB prefixes and full files at producer levels 3 and 19. For each lifecycle and wire, the byte-validation runner on CPU 0 used one decode per side in each of two alternating pairs, with full-output comparison to plaintext, output-length checks, source immutability and 64-byte guards. Cold used `decodeFrameInto` and `ZSTD_decompress`. Prepared used `NativeFrameDecoder.decodeIntoSlice` and a primed, retained `ZSTD_decompressDCtx`. Peak memory and exact compressed-input consumption were outside this experiment.

The host was an Intel Core i7-10700K. Both roles used one codec thread, Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu`, and `skylake+pku+sgx`. The reference was default-ASM libzstd 1.6.0 at upstream revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`. The fixture receipt records the producer, byte counts and SHA-256 for every plaintext and wire. [Reference build evidence](../../decode/zstd-default-asm-baseline-20261215/README.md)

| File | SHA-256 |
| --- | --- |
| Baseline executable | `27515df337e594584a26fa127f1baf38105f08ac502bf74bc54526567cca8105` |
| Raw low fields executable | `96e6c83aae73c0c627d814e2db194b285d6cf3a9a6b73a134fd31b7cc5150b79` |
| Top field executable | `1dfb0cd75dd51f51bf58aec707c3514e483238cd93e4020b45a305ddd7e40a4e` |
| libzstd 1.6.0 | `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b` |

## Offline verification

Run from this directory with Python 3.9 or newer.

```sh
sha256sum -c SHA256SUMS
python3 verify.py
tar -xOf measurements.tar.xz commands.txt
```

The archive contains both patches, build and test logs, raw byte and PMU reports, timing plans, checkpoints, every child report and its qualification receipt. The archived `commands.txt` gives the build/test invocations and equivalent measurement driver commands. Each raw report records its executable and arguments. The SHA-pinned PMU driver is available in the baseline tree. [PMU driver](../decode-dense-transitions-20261218/raw/instruction_matrix.py)

The offline verifier checks the reported executable, fixture hashes/lengths, decode APIs, validation and PMU counters. It reconstructs the timing windows from raw sibling ticks, paired durations and the recorded CPU-time/wall-time ratio, then cross-checks the driver's checkpoint. Only complete qualified windows contribute a throughput ratio.
