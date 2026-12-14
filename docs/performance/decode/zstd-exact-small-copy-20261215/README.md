# Exact small match routing: two completed matched pilot rejections

Both independent variants remain **unadopted** after complete seven-row
matched-lifecycle screens. Neither advances to full144. The exact non-overlap
route improves two controls but regresses SAO; adding exact short-overlap
kernels also regresses the target aggregate. These measured results replace
any expectation of a throughput win from the source-level missing route.

| Selected, SMT-qualified result | Non-overlap route A | Short-overlap route B |
| --- | ---: | ---: |
| Four-target geometric mean | 0.9821593984721287 | 0.9760304328743653 |
| Conditional target throughput CI95 | 0.9808409332..0.9849301378 | 0.9773779199..0.9809306382 |
| Three-control geometric mean | 1.0102165312466576 | 1.0079351394371832 |
| SAO full L3 cold | 0.9712104284186050 | 0.9624299966967830 |
| SAO full L3 retained | 0.9658905681647231 | 0.9573365811828957 |
| Dickens 1 MiB L3 retained | 1.0012813920332417 | 0.9941076294233672 |
| Mozilla full L3 retained | 0.9906733948394202 | 0.9908005193653859 |
| NCI 64 KiB L19 cold control | 1.0231174275777875 | 1.0191139566735332 |
| X-ray 64 KiB L3 retained control | 1.0124431107548009 | 1.0006934672143735 |
| XML 64 KiB L19 cold control | 0.9952846387739822 | 1.0040930122023330 |

Each screen contains **9 windows / 432 child reports / 7 qualified selections /
2 rejected SMT windows**, preserving 864 warmup and 2,592 measured pairs.
The combined archive retains both campaigns; their ratios must not be divided
to claim an incremental overlap-kernel benefit. Both were independently paired
with the same frozen f49 baseline.

## Source and exact-copy scope

Base main is `854f66b`, production-equivalent to
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. Each separate sibling worktree has
11 changed files and a complete 3,319-file src/tools/build identity. Exact paths,
source patches, before/after snapshots and probe identities are in raw.

A keeps `match_copy.append` unchanged as a scalar oracle and adds a small
`appendExactSmallOrGeneric` adapter. Only length3..7 with distance>=length uses
existing exact3 and exact4To7(false) kernels. Native shared current-frame history
and six Source validated contiguous-output callers use the adapter. Native
Wide's strict exact range expands from4..7 to3..7. Its source/frame/capacity
checks retain their order. No new allocation, noalias or padding permission.

Source ring seeds and the dictionary-to-ring-to-current bridge remain original
generic fallbacks. The six explicit Source routes are execute's wrapped,
staging and linear paths, fused_wrap, staged_match's current-output branch and
output_history's current-output branch. The history_workspace bridge remains
excluded. The package does not claim all Source paths were optimized.

B changes only `match_copy.zig` relative to A. It adds exact overlap3..7 for
distances1/2/3 and >=4. A one/two-byte period is captured before stores;
distance3 seeds three bytes before the first four-byte load; the last four-byte
load follows the first store so all generated source bytes are initialized.
Every write remains inside the logical match range. The original append and
23 existing kernels remain byte-identical. Twenty symbolic overlap combinations
and runtime append/history oracles verify the new bounds.

## Correctness and routing evidence

Each variant finishes ReleaseSafe 14/14 contracts, 12/12 ring controls,
97/97 Source controls, 39/39 real native controls and 13/13 in-place/disjoint
controls, plus ReleaseFast 11/11 probe-build steps, all exit0.

Tests compare entire output backing, logical written/literal progress, strict
suffix bytes, dictionary/current-frame transitions, error priority and retained
history. Public golden fixtures use pinned libzstd1.6.0 `ZSTD_compressSequences`:
1,200 sequences, 39,425 literals, mode0xa8, Huffman log7 and independently
generated 47,375-byte plaintext with SHA256. Both known-content-size and
unknown-content-size frames are reference-decoded before use.

Routing is observed rather than inferred. Known-size cold/retained calls allow
wildcopy and their eligible cold history copies enter the adapter. Unknown-size
and in-place calls use the strict Wide3 branch. The generic reference's split
flag stays zero for Wide hits. Full outputs, partial outputs, all backing guards
and immutable wires are compared. Test-only counters disappear from production.

Three initial A test generations preserved mistaken routing assumptions:
expecting Wide3 in every public cold call, then expecting zero Wide3 for every
cold call, then the diagnostic unknown-size case. Sources, patches, logs/exits
and direct runner receipts remain in the `nonoverlap/initial-*` and diagnostic
scopes. The final test uses the existing
`allow_wildcopy = !in_place && content_size != null` contract. No production
selector, output comparison, error assertion or performance gate was relaxed.

## Matched sampling and fixed gates

CPU choices are fixed at11,2,13,4,6, in that order; sibling busy must be<=1%.
Each window uses eight outer AB/BA rounds, three independent children per side,
two warmup and six measured native/reference pairs per child. Batch iterations
are64KiB=100, 1MiB=20, full=1. Child selection minimizes combined native and
co-timed reference duration, preserving every draw and rejected window.

A rejects SAO cold CPU11 and Dickens CPU11, then accepts CPU2; B rejects SAO
cold CPU11 and X-ray CPU11, then accepts CPU2. Every rejection includes raw
before/after eight-field `/proc/stat` ticks. The other first qualified windows
are retained. No performance-selected retry, new CPU or threshold relaxation.

The four targets and three controls were fixed before any build or timing.
Target GM>=1.03, conditional CI excluding parity, both SAO targets>=1.20 and
each row>=0.98 stay required. Full144 must also meet GM>=1.03, CI excluding
parity, SAO>=1.20 and every row>=0.98. Both complete pilots fail target GM/CI
and SAO gates; `screen_can_advance=false`, `full144_completed=false`.

The bootstrap function computes trial/base time. The displayed throughput
interval inverts it as `[1/time_high,1/time_low]`. Thirty-two target strata
preserve outer/internal pair order, with seed0x20261214 and2,000 resamples.
Intervals condition on selected child draws and do not include corpus or ASLR
selection uncertainty. This is a development-host result, not a leadership claim.

Public cold is `decodeFrameInto` vs `ZSTD_decompress`; retained is
`NativeFrameDecoder.decodeIntoSlice` vs retained `ZSTD_decompressDCtx`.
Same frozen Silesia plaintext and compressed bytes are used. Zig0.16.0,
ReleaseFast, x86_64-linux-gnu, skylake+pku+sgx, i7-10700K, one codec thread;
observer/packing CPU0. Every host fingerprint is unchanged within its window.
Builds finish before timing. Pinned libzstd1.6.0 SHA is `ff67de...`, baseline
probe SHA `f49ded7f...`; full identities are preserved. Memory/RSS/allocation
performance is not measured by these pilots.

## Generated-code diagnostic and next work

During A sampling, read-only objdump confirms baseline copyMatchFromHistory
490 bytes and candidate599 bytes, with three compiler_rt memcpyFast call sites
on both sides. There is no observed additional independent memcpy call to
assign the regression to. The diagnostic is not a dynamic cost attribution.

The measured rejection motivated a separate
[direct short-sequence candidate](../zstd-exact-short-sequence-20261215/README.md)
before the cold callback, preserving its literal backing writes and restoring
generic history's old path. Its completed pilot is near parity and also fails
the gates. That implementation, timing and validation belong to its own archive.

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

`raw.tar.xz` preserves all source identities, failures, terminal validation,
sampler source/import identities, raw children, selection, SMT ticks, paired
statistics and overlap proof. It excludes ELF, libraries, cache and corpus.
Pure replay does not build, decode or start timing. Main production is unchanged;
the complete Zstd performance objective remains active.

The first formal replayer rejected the two passive source-audit prefixes that
were preserved alongside A/B. Its script/log/exit are retained in `first-replay/`.
Only the loader's allowed-prefix check was corrected; the raw archive and gates
were not changed. Final positive and negative CLI checks pass, with 19/19
resealed semantic mutations rejected.
