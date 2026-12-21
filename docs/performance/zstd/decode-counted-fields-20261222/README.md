# Zstandard decoded-size preflight on x86-64

The allocating decoder must determine how much space to reserve for a compressed block when a frame omits its content size. Baseline cycle profiles attributed 34.15% and 37.48% of whole-probe cycles to the scalar sequence reader on the 64 KiB L3 and 1 MiB L19 samples. The probe included both decoders and output verification. The candidate reuses the existing grouped FSE reader in the sizing pass when three freshly parsed compression tables prove the fields fit a 56-bit group. A 64-bit physical lookahead and at least one following sequence are required for each grouped read. The checked reader handles the tail. The ordinary counting loop checks literal consumption, history offsets and arithmetic after each read and validates Huffman termination before publishing continuation state.

## Allocating decode results

The main comparison used baseline `e3146d052d12469dee4a54a6524ccc883a14225b` and candidate `c32a788d9572797debac4212e65d740626c9527b`. Each target wire concatenates Mozilla and Dickens prefixes with the content-size fields omitted. The sizes below are per member. The geometric mean of the four direct paired speedups was **1.44115×**, with a conditional paired bootstrap 95% interval of **1.43569–1.44707×**. All eight controls met the 0.98× floor. The lowest control was the single Mozilla 1 MiB L3 frame at 0.98159×.

| Member size and level | Total wire bytes | Baseline MiB/s | Candidate MiB/s | libzstd MiB/s | Paired candidate / baseline |
| --- | ---: | ---: | ---: | ---: | ---: |
| 64 KiB, L3 | 43,047 | 209.9 | 287.2 | 1,342.5 | 1.36766× |
| 64 KiB, L19 | 38,247 | 202.3 | 262.9 | 1,085.2 | 1.30007× |
| 1 MiB, L3 | 1,028,642 | 321.4 | 475.4 | 1,211.8 | 1.48299× |
| 1 MiB, L19 | 954,166 | 354.1 | 572.6 | 1,190.7 | 1.63589× |

The throughput columns use the output size and median per-call duration for each role. The reference column uses the reference observations in candidate processes. Paired ratios use adjacent processes. The candidate reached 0.2146–0.4814× the reference on these targets. The public allocator still performs a sizing pass followed by an output pass. A follow-up used the reference decoder’s block-by-block output counts and Zig 0.16.0 ArrayList growth policy to check whether a whole block maximum already fits in spare capacity. Both pairs of 64 KiB members had zero eligible blocks. For the 1 MiB members, 27 of 62 L3 blocks and 19 of 31 L19 blocks qualified. These counts distinguish the cases a direct write into existing capacity can reach.

The separate pilot used Samba and XML on top of the experimental `6c865796` known-size concatenated decode branch. Its candidate kept an extra source-level parsed table value before resolving repeats. Its four target rows reached 1.45320× (1.44880–1.45628×). Three pilot controls fell below 0.98× in the initial all-sample sweep. All eight controls met that floor in its independent qualified sweep. The main-source all-sample sweep reached 1.43750× with all eight controls above the floor. The archive retains every observation from both sweeps and both revisions. Applying the archived pilot/base-from-main.patch to e3146d05 reconstructs the pilot baseline. Apply pilot/candidate.patch on top to reproduce its timed source.

## Measurement and compatibility

Zig 0.16.0 compiled ReleaseFast x86_64-linux-gnu libraries with `skylake+pku+sgx`. The reference was the default-assembly libzstd 1.6.0 build at `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, library SHA-256 `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`. The single-threaded probe used CPU 5 on an Intel i7-10700K with SMT sibling 13. The host used the powersave frequency governor. The Vort call allocates and returns output with `decodeFrameAlloc`, then frees it. The reference calls `ZSTD_decompressBound`, allocates, calls `ZSTD_decompress`, shrinks excess capacity and frees the output. Each timed batch checked its final output against the plaintext outside the clock interval and verified input identity. The allocator and resident input pages were warm across calls.

Each all-sample sweep ran eight alternating adjacent pairs on each of 12 rows. The independent confirmation required child CPU time of at least 95% of elapsed time, a maximum-to-minimum timed batch ratio of at most 1.20 for each codec, and at most 1% sibling CPU activity. It accepted eight children per row in BCCB/CBBC order. The final sweep accepted 96 of 115 attempted children. Each child ran two warmup and four measured batches. The confidence interval resamples the four accepted adjacent-pair ratios across the fixed rows. It describes this host and sample set.

A separate glibc allocation trace covered 12 conditions per build. Each baseline/candidate pair had identical allocation counts and peak usable heap bytes, and every call released its allocations. This measurement covers traced glibc allocations through output release. The bridge library’s .text section grew from 261,462 to 262,742 bytes. The allocating entry point’s static stack reservation fell from 68,360 to 56,168 bytes. The environment file records both prologues. Runtime stack high-water, process RSS and allocator overhead require separate measurements. Full-output differential verification covered 12 Silesia members at 64 KiB, 1 MiB and full size, two compression levels and two frame shapes. Both builds returned the original plaintext for every one of the 144 wires and preserved all input bytes. The ReleaseSafe filtered test run passed 14/14 tests, including scalar/grouped cursor equivalence and the new size, history and continuation-state checks. The ReleaseSafe test, check and check-wasm command exited 0 with 573/573 steps successful, 6,553 tests passed and two skipped. A subsequent audit found that its shared Zig cache supplied the root test executable from the earlier vort-zstd-decode-20261221 checkout. The archived log identifies object f33566d472ab8567a81937202e7c69e0 and a cached compile step. The executable contains the earlier dense-copy guard test and lacks the counted-fields test name. The complete command result therefore provides partial current-source coverage. The filtered run and the separate 144-wire differential exercised the measured candidate.

## Reproduction

From this directory, `sha256sum -c SHA256SUMS` checks the package. `python3 -B verify.py` recomputes accepted windows and target ratios from the individual child reports. The archive includes the two patches, original drivers, per-role binary identities, fixture manifests, raw timings, memory traces, oracle hashes and pilot CPU profiles.

Replay the main comparison on a host with the recorded CPU topology and features. Pass absolute paths to the Silesia files, the reference library and optionally the frozen wire directory for the 144-wire differential check.

```sh
sh replay.sh /path/to/silesia/files /path/to/libzstd.so.1.6.0 /path/to/frozen/fixtures
```
