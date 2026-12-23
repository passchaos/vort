# Zstd fused sequence output in the incremental push decoder

**Rejected under the registered throughput and control gates.** The first complete physical matrix compared the fused candidate to the second-release push ELF and the pinned libzstd 1.6.0 DStream under the same lifecycle. [Sealed decision](receipt.json) · [All rows and intervals](rows.csv)

| Eight warm owned-history rows | Candidate / baseline [95% CI] | Candidate / libzstd [95% CI] | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s |
|---|---:|---:|---:|---:|---:|
| Checksum on | 1.09421× [1.08846, 1.09964] | 0.16594× [0.16491, 0.16704] | 188.70 | 206.48 | 1244.33 |
| Checksum off | 1.09507× [1.09091, 1.09930] | 0.15580× [0.15478, 0.15684] | 191.42 | 209.62 | 1345.41 |

The two target groups each needed a candidate/base geometric mean of at least 1.03 and a paired 95% lower endpoint above 1. Every additional control needed a first-phase point estimate of at least 0.98. The minimum of the six controls was **0.97376×**. The group estimates use equal weights across rows. [Preregistered workloads and decision](plan.json)

| API/lifecycle control | First-phase candidate / baseline [95% CI] | Independent confirmation [95% CI] |
|---|---:|---:|
| on-dickens-1m, bound, warm, 4 KiB input | 0.97376× [0.94576, 0.99604] | 0.98132× [0.97834, 0.98496] |
| on-dickens-1m, stable, warm, 4 KiB input | 0.99075× [0.98033, 1.00027] | — |
| on-ooffice-1m, bound, warm, 4 KiB input | 0.98444× [0.97016, 1.00509] | — |
| on-ooffice-1m, stable, warm, 4 KiB input | 0.99589× [0.98448, 1.00338] | — |
| on-ooffice-1m, owned, cold, 4 KiB input | 1.08647× [1.07791, 1.09677] | — |
| on-dickens-full, owned, warm, 64 KiB input | 1.13751× [1.12873, 1.14726] | — |

The first-phase control trigger selected [16] and added the fixed on/off Dickens anchors 0 and 8. The separate long batch completed 24 qualified visits. Its own estimates are reported in the row table; the initial full-matrix decision remains the registered gate.

## Workload and measurement

Eight matched checked/unchecked wire pairs cover Dickens and Ooffice 1 MiB and full files, plus independent mr, Mozilla, Reymont and Samba slices. Each pair has identical plain bytes, block payload and chunk schedule. Removing the four-byte checksum and flipping the frame checksum flag produces the exact unchecked wire. All 16 wire files decoded to the expected full bytes with the pinned upstream library. The six additional controls cover caller-bound ring history, stable output, cold ownership and 64 KiB chunks. The CSV records compressed bytes, output bytes and each input/output chunk size. [Row data](rows.csv)

Host Intel(R) Core(TM) i7-10700K CPU @ 3.80GHz, Zig 0.16.0, ReleaseFast `skylake+pku+sgx`, one thread per role. The C driver used `NativeIncrementalFrameDecoder.step` or `stepStable`, finish and reset, and the corresponding `ZSTD_decompressStream` and session-only reset. Warm calls reused prewarmed contexts. Cold calls included creation and destruction. The reference library is identified by SHA-256 `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`. Its complete original compilation flags were unavailable.

The coordinating process ran on CPU 0. Each triplet held the pre-existing shared lock and ran three processes on CPU 6 with SMT sibling 14. Immediately before each child, a 200 ms check required positive idle/iowait ticks only on both CPUs and no conflicting matched clock. A maximum of ten prechecks per role was allowed while holding the lock. An accepted child had sibling busy fraction at most 1%, thread CPU/wall at least 95% for every frame, and a maximum/minimum batch time ratio at most 1.20. Each row accepted the six role permutations once. Ratios paired the median time of frames inside each qualified visit. Each row resampled its complete triplets 10,000 times, using identical draws for candidate/base and candidate/reference. Each target group recombined its eight row draws before taking percentile endpoints 249 and 9749.

The prior independent PMU screen measured fewer instructions. These throughput results come from the ordinary uninstrumented clock driver. The baseline is the byte-identical second-release ELF from the original build and its projected source-tree rebuild. The fusion changes one source file, keeps the existing bridge and HUF object, and uses the exact previous input geometries. The candidate source is bound by the full source tree, patch and compiled ELF. [Source patch](candidate.patch.gz) · [Measured ELF delta](candidate-image.zst) · [Identity and receipts](receipt.json)

## Correctness and memory

The independent clock-free pass checked all 66 row/role conditions and matched 15,926 per-step records in each Vort version. Those records include progress, history/output guards and resource counters. Every timed frame also had to match its role’s exact read, written, step, retained/peak/fixed byte and shift counts plus all output bytes. The separate ReleaseSafe directed contract passed 19 tests with 2,922 matching public error-prefix events. No new allocation counters were added to the timed decoder.

Vort byte bounds report decoder-owned retained and peak storage and the fixed bridge context separately. Libzstd reports retained bytes including DCtx and does not expose a matching peak query here. Caller-bound history and full external input/output bytes have their own columns. The observations cover completed frames including physically rejected visits and are requested/retained byte counts. [All resource ranges](memory.csv)

## Raw evidence and replay

The main phase obtained 132/132 qualified triplets from 435 attempts. Every rejected physical precheck, partially executed visit, successful child, raw frame and phase terminal is preserved. The last qualified visit completed at 2026-12-23T08:33:10+08:00. The default verifier reconstructs the complete archive and reruns the physical and statistical decisions. Optional native replay reconstructs the measured baseline and all inputs from the published block-local-checksum clock package, applies the source patch and ELF delta, loads the pinned reference, and checks every normal and clock-free condition. It requires compatible x86-64 Linux and scratch storage supporting executable mappings. [Raw bundle](observations.tar.zst) · [Verification program](verify.py)

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
python3 -B verify.py --replay --siblings /path/to/docs/performance/zstd
python3 -B verify.py --extract-to /path/to/empty-directory
```

The published source patch uses gzip to preserve its exact unified-diff bytes. The original verifier, patch, README and handoff manifest are also in [publication-originals.tar.xz](publication-originals.tar.xz).
