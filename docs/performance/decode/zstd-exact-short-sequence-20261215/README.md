# Direct exact short sequences: completed pilot, below acceptance gates

The direct hot-path candidate completes seven qualified matched rows with
target GM **1.0015081558932513x**, conditional throughput CI95
**0.9992112124558444..1.004276084851959x**, and control GM
**1.005236909478972x**. The gain is below 3%, the interval includes parity and
both SAO targets remain below 1.20. It is **unadopted**, with no full144 run.

| Qualified row | Candidate / frozen f49 |
| --- | ---: |
| SAO full L3 cold | 0.9967324582173277 |
| SAO full L3 retained | 0.9971303673534907 |
| Dickens 1 MiB L3 retained | 1.0028462654343888 |
| Mozilla full L3 retained | 1.0093761899981288 |
| NCI 64 KiB L19 cold control | 1.0030178935122134 |
| X-ray 64 KiB L3 retained control | 1.0081922896332207 |
| XML 64 KiB L19 cold control | 1.0045075986697605 |

This is a separate third strategy after the
[two exact-small routing rejections](../zstd-exact-small-copy-20261215/README.md).
Every strategy is independently paired against f49; ratios from separate
campaigns are not divided to claim an incremental benefit.

## Source and operation scope

The sibling worktree is
`/home/passchaos/project-z/vort-zstd-exact-short-sequence-20261215`, based on
`854f66b`. Main production remains equivalent to frozen
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. The raw bundle contains 13-file
source patch/preimages/snapshots and a complete 3,321-file identity map.
Unmodified third-tree controls share identical inodes with main to recover
space; dirty/new files were explicitly excluded. All control content hashes
remain equal and the snapshot/linked-control receipt preserves that scope.

A new 47-line private `exact_sequence_copy.tryAppend` executes an admitted
3..7-byte sequence inline before the old cold callback. Every decline occurs
before any output/progress mutation. It validates literal extent, frame start,
capacity with subtraction and positive current-frame offset. It retains the
original cold literal fragment byte-for-byte: short literals, including LL 0,
may use the existing 16-byte temporary move only under the old capacity/source
padding condition. Those temporary backing bytes are not normalized away.
Match copying uses the previously validated exact overlap/non-overlap kernels.

The measured candidate executable SHA256 is
`daee2927f2f2e04513c2e273a91debe6bbb8e4334749a74759a92c2aac82dc39`;
the complete source patch SHA256 is
`a8a2b72f6ef974c60a0ad4f284e12b76723e35758bbc422bab338666d70be56b`.
The frozen candidate, ready receipt and all trial reports bind the same identity.

Native generic `appendRepeatedMatch` is restored to the original scalar
`append`; no short-copy condition is injected into every generic history call.
The Wide strict exact3 branch and six Source current-arena routes retain the
previous behavior. Ring seeds and the dictionary/ring/current bridge stay
original. No new allocation, noalias, format or unchecked padding permission.

The direct branch follows the existing 16-byte sequence wildcopy fast paths.
If eligibility fails, it executes the original cold callback with its original
unlikely hint. Successful short sequences avoid the cold callback/history
function layers, but that source-level removal does not prove an operation win.

## Correctness and source verification

ReleaseSafe passes **16/16** exact-copy/history/public/composite contracts,
**12/12** ring controls, **97/97** Source controls, **39/39** real native controls
and **13/13** in-place/disjoint controls. ReleaseFast probe build completes
**11/11 steps**. Every final receipt terminates with exit 0.

The composite test compares `tryAppend -> original cold on decline` against
always-original-cold, with complete backing, logical written/literal progress,
literal scratch immutability, exact errors and 16-byte temporary literal writes.
It covers ML0..16, LL 0..20, offsets0..40, frame/literal boundaries, exact/extra/
truncated capacity and chained success/failure. All declines first verify that
buffer and progress are untouched. Public cold/retained/unknown/in-place golden
fixtures keep independent libzstd 1.6.0 wire/plain SHA binding and full buffers.

The first compile rejected an unlikely hint placed after the new statement.
Original source and failed command/log/exit remain in
`sequence/initial-branch-hint-compiler-failure/`. Moving the hint to the first
statement of the fallback conditional preserves the cold behavior; no decoder
assertion, data comparison or gate changed.

## Matched lifecycle sampling

The fixed seven-row screen retains **12 windows / 576 children / 7 qualified /
5 SMT rejects**, with 1,152 warmup and3,456 measured pairs. SAO cold and Dickens
first CPU11 windows are rejected; XML CPU11,2,13 are rejected, then CPU4
qualifies. Each row selects the earliest qualified CPU in 11,2,13,4,6 order,
using the unchanged 1% sibling limit. No performance-selected retry occurred.

Each window has eight outer AB/BA rounds, three children per side, two warmup
and six measured internal native/reference pairs, batch counts 100/20/1 for
64KiB/1MiB/full. Child selection minimizes combined native+co-timed reference
duration and keeps every draw. Raw before/after 8-field SMT ticks and host
fingerprints are preserved, and every selected child validates full output,
guards and immutable input.

The four-target 32-strata paired log bootstrap uses fixed internal ordering,
seed 0x20261214 and 2,000 resamples. Its time interval is inverted for throughput.
The selected-median GM and paired bootstrap center differ; neither is replaced
with a more favorable statistic. The interval conditions on selected children,
not corpus or ASLR-selection uncertainty.

Cold APIs are `decodeFrameInto` / `ZSTD_decompress`; retained APIs are
`NativeFrameDecoder.decodeIntoSlice` / retained `ZSTD_decompressDCtx`.
Identical frozen Silesia plaintext/compressed wires are used. Zig 0.16.0,
ReleaseFast, x86_64-linux-gnu, skylake+pku+sgx, i7-10700K, one codec thread;
observer/analysis CPU 0. Pinned libzstd 1.6.0 has SHA `ff67de...`; f49 probe SHA
`f49ded7f...`. Exact hashes and argv are in raw. Builds finish before timing.

The original gates are unchanged: complete 144 rows, whole/target GM>=1.03,
conditional CI excluding parity, both SAO targets>=1.20, every row>=0.98.
This candidate meets the pilot row floor but fails improvement/CI/SAO gates,
so `screen_can_advance=false`, `adopted=false`, `full144_completed=false`.
No new memory/RSS/allocation, portable-target acceptance or leadership claim.

## Replay and next direction

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

`raw.tar.xz` preserves source identities, original compile failure, final
validation, literal/arithmetic proofs, tooling, every child, SMT/host records,
selection and statistics. It excludes ELF, libraries, cache and corpus.
The replayer reuses the prior package's pure paired-sampling verifier with a
12-window parameter; the prior nine-window default remains unchanged.
Positive replay and all **18/18** resealed semantic mutations complete with
exit 0. The shared helper's A/B default results remain identical to the
published positive and 19-mutation negative JSON structures. The archive has
719 members: 718 indexed files and their SHA256 manifest; raw bytes remain frozen.
[verification.json](verification.json) binds the publication checks and
the authoritative candidate/source identities.

The three completed copy strategies do not justify further copy-branch tuning.
The [next experiment](next-experiment.json) isolates complete eight-symbol and
five-symbol Huffman phases into separate machine functions, with at most one
call per phase and one final reader/position publication. Its first control
retains the old table, schedule, guards and stores. All driver/prologue/handoff
costs count toward the same declared spill/branch gates; failed generated code
stops before timing. This boundary is unimplemented and has no predicted gain.
Independent stream bounds and original errors/backing contracts remain hard
constraints. The complete Zstd leadership goal remains active; main production
is unchanged.
