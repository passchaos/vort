# Actual Zstd paths and matched machine-code profiles, December 15

All **144 diagnostic lifecycle reports are complete**. The fixed seven
conditions execute **zero eight-symbol bulk batches**. Existing original
f49 profiles identify the five-symbol bulk loop as a substantial actual
hotspot, and show that the default-ASM libzstd uses X2 on X-ray. This closes
the execution-coverage gap left by the rejected packing/reset experiments.
No optimized decoder is adopted and no new throughput improvement is claimed.
The industry-best decoder objective remains active.

## Actual public-path coverage

The diagnostic uses the original 72 compressed fixtures and cold/prepared
whole-buffer APIs, without recompression. Both lifecycle reports validate
full bytes, exact lengths, input preservation and destination guards.
Prepared priming is checked but unrecorded. The full matrix observes
15,792 eight batches and 4,342,530 five batches; eight executes on 14 wires,
or 28 lifecycle conditions. Cold/prepared batch counts agree on every wire.

| Fixed condition | HUF calls | Tree widths | Eight batches | Five batches | Sequence implementation acceptances |
| --- | ---: | --- | ---: | ---: | --- |
| SAO full L3 cold | 306 | 9x228, 10x76, 11x2 | 0 | 222,417 | Dense 82, Wide 109, Generic 115 |
| SAO full L3 prepared | 306 | 9x228, 10x76, 11x2 | 0 | 222,417 | Dense 82, Wide 109, Generic 115 |
| Dickens 1 MiB L3 prepared | 8 | 11x8 | 0 | 2,142 | Dense 7, Wide 1 |
| Mozilla full L3 prepared | 942 | 8x5, 9x213, 10x241, 11x483 | 0 | 451,678 | Medium 253, Dense 468, Wide 183, Generic 38 |
| NCI 64 KiB L19 cold | 1 | 9x1 | 0 | 105 | Medium 1 |
| X-ray 64 KiB L3 prepared | 1 | 10x1 | 0 | 2,851 | Wide 1 |
| XML 64 KiB L19 cold | 1 | 9x1 | 0 | 147 | Dense 1 |

Counts are actual loop iterations and accepted implementation calls, not
predicted route eligibility or numbers of sequences. Tail-five iterations
are retained separately in every report. Ordinals refer to HUF calls.
The observer covers LargeFour and five named sequence paths; it excludes
other routes, Source-facade boundaries and X2 internal reservoirs.
Unobserved X1 state is explicitly null for X2 and declined routes.

Two parsers read all original wire bytes and verify their frozen SHA256.
They agree on 7,423 compressed blocks and 5,555 HUF calls across 72 wires.
Every observed source offset binds to one compressed block, with at most
one HUF call per block. Header witnesses are archived; omitted payload
bytes are not independently authenticated by those offline witnesses.

## Exact uninstrumented IP attribution

The four fixed profiles use the original, uninstrumented f49 executable
and default-ASM libzstd 1.6.0. Builds finish before sampling; all four
first CPU11 attempts satisfy the original eight-field sibling busy limit.
SAO cold/prepared use 100 decodes per inner round; NCI and X-ray use 1000,
with warm2/measured6, one codec thread and `cycles:u` sampling at 997 Hz.
All command, stdout, stderr, exit, perf.data, raw sample and MMAP records
are preserved. These are fixed whole-process profiles, not an A/B timing
campaign or four independent per-round profiles.

| Profile | Native five body/refill / Native DSO | Native readModeSequence / Native DSO | Reference actual HUF loop / libzstd DSO | Sibling busy |
| --- | ---: | ---: | --- | ---: |
| SAO full L3 cold | 27.18% | 15.18% | X1 ASM 35.89% | 0.3338% |
| SAO full L3 prepared | 27.24% | 15.55% | X1 ASM 36.16% | 0.3338% |
| NCI 64 KiB L19 cold | 4.99% | no sampled function entry | X1 ASM 2.73% | 0.9804% |
| X-ray 64 KiB L3 prepared | 59.59% | no sampled function entry | X2 ASM 67.17% | 0.0000% |

The NCI profile has only 317 total samples and X-ray 834, so their small
groups have limited resolution. Absence of samples does not mean a
function never executes. SAO has 14,041/14,010 total samples.

All 29,100 target DSO samples map through their preceding executable
MMAP and the exact ELF PT_LOAD file offset to linked instruction addresses.
Function ranges agree with original `nm -S` and ELF symbols. Native loop
ranges bind to instruction boundaries and actual backwards branches;
upstream zero-sized ASM symbols use byte-verified disassembly through the
last return, with both same-address symbol aliases checked. Three libzstd
PLT samples have no sized ELF function and remain in the DSO denominator.
Mapped/unmapped counts and periods close exactly.

Native eight guards are `[0x12b2700,0x12b272c)`, eight body/refill
`[0x12b272c,0x12b2bc5)`, five guards `[0x12b2c40,0x12b2c6c)`, and five
body/refill `[0x12b2c6c,0x12b2f45)`. No eight-range samples occur in the
four profiles. This supports the separate diagnostic execution evidence;
sampling alone is not an execution counter.

Each percentage uses its own DSO's self sample periods. The Native DSO
also contains SHA validation, I/O and harness code. The entire process
contains both codecs. These weights do not establish inclusive cost,
causal cycles, total runtime call counts, or a native/reference speed ratio.
The latest separate full performance baseline remains
[Vort/reference GM 0.828242](../zstd-default-asm-baseline-20261215/README.md).

## Source identity and ordinary-root behavior

The worktree starts at `604853a`, with production source at the
`8e9f46beab8d882ebae7aa49990653bcabe65f70` epoch. The new
[diagnostic CLI](../../../formats/zstd-decode-coverage.md) enables a
compile-time observer from its root. Library roots without that declaration
compile callbacks out. It is an executable, not a Zig test root, and keeps
the production extern X2 route.

The ordinary comparison root is rebuilt separately. Three key functions
have exactly the original f49 machine bytes: Native reservoir (2,919 bytes),
LargeFour Native (2,670 bytes) and GenericSplit (1,210 bytes). This is an
exact check of those functions, not a claim that the whole ELF is identical.
Source preimage, patch, complete observer/tool sources, ordinary ELF and
both profile ELFs are preserved for verification.

The original probe SHA256 is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
The reference SHA256 is
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`,
revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC11.4.0,
`-O3 -DNDEBUG -march=skylake -fPIC`, `ZSTD_NO_ASM=0`.
Zig 0.16.0 LLVM ReleaseFast targets x86_64-linux-gnu,
`skylake+pku+sgx` on Intel i7-10700K. Observer/analysis uses CPU0,
diagnostic/profile-probe builds CPU6; sampling tries 11,2,13,4,6, taking
the first qualified CPU. After all profiles are terminal and frozen,
the initial full correctness gate expanded its CPU6 affinity to
1-6,9-14; that command and per-thread transition are preserved as history.
The final Safe gate uses CPU1-5,7-15 with four build jobs; the default gate
uses CPU1-6,9-14 with eight build jobs. These are correctness gates after
sampling, with separate commands and receipts.
No codec memory/RSS comparison is measured.

## Next implementation boundary

Further eight-loop packing/reset microvariants do not address the fixed7
executed hot path. Prioritize a structural study of common-width Huffman
decoding and the X1/X2 selection/build cost, then the real sequence executors.
X-ray width10 and libzstd's actual X2 use provide a concrete comparison;
they do not prove that widening Vort's X2 route will improve end-to-end time.
Existing rejected X2/table experiments must be checked before selecting
a new implementation. Preserve Source and malformed-input contracts.

The current general X2 kernel supports width10. X-ray instead misses its
selection budget: 57,077 regenerated literals and 47,495 compressed bytes
give 83.21%, above the ordinary 66% limit. Its 1,649 sequences enter the
sparse sequence band, but 47,438 stream bytes exceed the sparse 55% budget.
The width7/64KiB wide-X2 condition also does not apply. This is a selector
and kernel-cost boundary, not a missing width10 decoding feature.

An [older X-ray gate experiment](../../zstd-xray-huffman-gate-20261116.md)
already relaxed 66% to 100% and measured a regression on its older wire
and reference. It does not establish a current-source negative result,
but rules out treating a threshold edit as an untested new idea. The next
implementation must address actual kernel/table cost and demonstrate a
new matched end-to-end result, rather than merely admit more blocks.

Acceptance remains the complete matched full144 timing matrix,
whole/target GM >=1.03 with a positive CI excluding parity, both SAO
conditions >=1.20, and every row >=0.98. This 144-report diagnostic matrix
does not satisfy the performance gate.

## Validation and offline replay

Validation receipts, CLI boundary checks, archive identity and package-local
replay are recorded in `verification.json`. The raw archive retains all
144 reports, four original profiles, exact ELF/code metadata, source,
commands and terminal receipts. Post-profile build validation and final
CLI source-restoration receipts are retained separately in `gate-records.tar.xz`.
Corpus payloads and build caches are
excluded. Header witnesses preserve their stated authentication boundary.
Package-local replay never executes a codec or profiler.

The primary raw SHA256 is
`4abec7a0562372fa565ea727781f0ea5738adf3699e02e29148b5ed846c8afc4`:
8,256,792 compressed bytes, 97,567,370 uncompressed bytes, 970 members
and 969 indexed files. Every indexed SHA256 and byte length is checked.

The subsequent [pointer-reservoir screen](../zstd-pointer-reservoir-20261215/README.md)
measures a target geomean of 1.003628x over the original Vort probe.
Both SAO rows remain below the adoption threshold. The subsequent
[13-bit X2 screen](../zstd-staged-x2-13-20261215/README.md) verifies
successful dispatch on X-ray L3 and records a target geomean of 0.962587x.
Both candidates remain experimental. These later measurements have
separate raw archives.

Both original-source `test check check-wasm` gates have terminal exit 0:

| Configuration | Original receipt prefix | Exact final stderr summary | Summary line |
| --- | --- | --- | ---: |
| ReleaseSafe | `full-gate-space-rerun` | 573/573 steps succeeded; 6533/6535 tests passed (2 skipped) | 572 |
| Default | `full-gate-default` | 573/573 steps succeeded; 6533/6535 tests passed (2 skipped) | 708 |

The sealed `gate-records.tar.xz` has SHA256
`2a27181c2c7a0d7a11255128db01a1341ae4da19d0bc720ce7344d34c716571b`,
43,860 compressed bytes, 936,023 uncompressed bytes, 125 members and
124 indexed files. Safe/default command, stdout, stderr, exit and receipt
hashes are separate members. Observer-contract exit 0 and final CLI
source-restoration receipts are included. The initial Safe attempt lacks
a terminal exit receipt; the earlier `full-gate-rerun` exited 1 with
568/573 steps succeeded and two failed steps, including a recorded
`No space left on device` error and a killed compiler. Both attempts remain
under `history/`; neither supplies the successful-gate result.

This completes verification for the original `604853a + observer` stage.
The source-stability receipt and a read-only sealing check match exactly
the seven frozen source/build identities; `src/zstd.zig` is
`4574790a06d5a7c0155ade338f11d55a86ada8fa1118d273c8b7b5ab2adc034a`
and `build.zig` is
`7440734c67d7ac7bb9e618a9991bb3c1bc96489ec88bdba4ccb1091e1e55daec`.
The proof does not audit every dependency or independently observe source
continuously during the gates. It does not certify a later Generic pilot
or the complete rebased tree. The original-stage scope stays separate from
the post-rebase integration receipts below.

The independent `gate_replay.py` checks all gate member hashes and extents,
the two exact final summaries and exits, original commands, historical
failures, frozen source identity and this scope. Its twelve in-memory
negative mutations repair internal hashes where appropriate and reject
false success, incomplete summaries and expanded source claims. Concrete
command/stdout/stderr/exit receipts are in `gate-verification/`.
These checks and the existing primary replay use Python only:

```sh
/usr/bin/python3 -B gate_replay.py
/usr/bin/python3 -B gate_replay.py --negative-tests
/usr/bin/python3 -B gate_replay.py --check gate-verification/positive.stdout
/usr/bin/python3 -B gate_replay.py --negative-tests --check gate-verification/negative.stdout
/usr/bin/python3 -B replay.py --check replay-result.json
/usr/bin/python3 -B replay.py --negative-tests --check negative-replay-result.json
sha256sum --check SHA256SUMS
```

The primary raw archive and its seven source files remain byte-stable.
The checksum inventory includes the final gate and replay artifacts.

## Post-rebase integration

Revision `cc7e73ce9a2997272a44a749c10527322a154761`, based on
`41428c0410734b8164b000bb56c62bda04613877`, preserves all seven frozen
source/build/tool identities. The intervening production-code change from
the original gate base is `src/snappy/match_copy.zig`; its diff is retained.
The post-rebase ReleaseSafe observer tests and ReleaseFast diagnostic tool
build ended with exit 0: **16/16 steps succeeded; 12/12 tests passed**.
Seven format, evidence-replay, checksum and whitespace checks also ended 0.

The freshly built tool decoded SAO full L3, X-ray 64 KiB L3 and NCI 64 KiB
L19 in both cold and prepared lifecycles. All six reports ended 0, passed
full output, size, input-snapshot and destination-guard checks, and matched
every original execution record except process-dependent stream addresses.
SAO retains 306 LargeFour records and sequence counts `[0,0,82,109,115]`;
X-ray retains one record and `[0,0,0,1,0]`; NCI retains one and `[1,0,0,0,0]`.
This is integration evidence, with no timing or performance claim.

`integration-records.tar.xz` retains 42 indexed files: commands, terminal
receipts, reports, source identities and the intervening code diff. The
archive is 51,376 bytes, SHA256
`0e2a12ccb4682cf32b25707b1fe73be4f8f211c2f60d74c36426e6350c9147b5`.
`integration_replay.py` verifies its identities, source equality, exact build
summary and all six report comparisons against the original raw archive:

```sh
/usr/bin/python3 -I -B integration_replay.py --check integration-verification.json
```

Offline replay authenticates archived receipts; the original corpus payloads
are omitted and are not decoded again. The original full gates were not
repeated after rebase, and their scope remains the original source stage.
