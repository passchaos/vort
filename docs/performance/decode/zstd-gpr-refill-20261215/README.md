# Pure GPR refill: complete screen remains below gates, December 15

The single refill control passes correctness and complete-operation CG gates
but **fails the fixed seven-row performance screen**. Target GM is
**0.980442x**, with conditional throughput CI95 **[0.978143,0.982694]**;
control GM is **0.954025x**. The decision is **`REJECT_PERFORMANCE`**.
No adoption or full144 candidate matrix follows. The complete industry-best
Zstd decoder objective remains active.

| Fixed row | Role | Candidate / original f49 | Conditional throughput CI95 | CPU |
| --- | --- | ---: | --- | ---: |
| SAO full L3 cold | Target | 0.967025 | [0.963698,0.971794] | 6 |
| SAO full L3 prepared | Target | 0.969153 | [0.962827,0.976536] | 11 |
| Dickens 1 MiB L3 prepared | Target | 0.998874 | [0.993865,1.000330] | 11 |
| Mozilla full L3 prepared | Target | 0.987065 | [0.985856,0.989713] | 11 |
| NCI 64 KiB L19 cold | Control | 0.989500 | [0.985307,0.992389] | 2 |
| X-ray 64 KiB L3 prepared | Control | 0.896849 | [0.893150,0.900520] | 11 |
| XML 64 KiB L19 cold | Control | 0.978462 | [0.976896,0.979625] | 13 |

Each row uses the GM of eight selected outer batch-median ratios. These
compare candidate Vort with unmodified Vort, with the same default-ASM
libzstd co-timed in every child. The earlier whole-X1 candidate is not the
baseline, and cross-campaign ratios do not prove an incremental gain. The
[complete default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md)
remains the latest measured public full-matrix ranking, at0.828242x.

## Single control and exact contracts

The isolated sparse worktree starts from
`e937902a9cfa566b07bdec9b18dc5528f141eb90`, whose production source matches
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. The three changed source files
are the root binding, the150-line `huffman_gpr_refill.zig` module and the
reused696-line independent test module. The original reference body is
unchanged. After exact module/helper name substitution, root routing,
initialization and final publication equal the previous whole-X1 control.

The kernel changes only the two refill templates and their placeholders.
After BSF obtains ctz in RAX, old bits is dead; its register holds the byte
count while input retreats. RAX retains the original ctz. The new load/OR1
and `(ctz & 7)` shift recreate exactly the old reservoir. No GPR is added,
and table, guards, PINSRB packing, store order, selector and all clobbers
remain unchanged. XMM0 remains a declared clobber for this isolated control
but the new refill does not use it. Each batch removes eight ctz GP/XMM
save/restore instructions; five bounds MOVQ transfers remain.

The original eight-then-five checkpoints, four independent `base+7` input
guards, width<=7 eight admission, stream-major eight stores and symbol-major
five stores are retained. Eight reads all eight symbols of a stream before
its8-byte store; all four stream stores precede refills0..3. The common
exit performs one Reader/position publication. Source borrowed-table calls
use the shared Native wrapper on supported targets; no noalias promise is
added. Portable/WASM, prepare/tails and X2 behavior retain the original code.

## Actual codegen and terminal validation

| Full static scope | Instructions | Conditional branches | Explicit stack references | Calls |
| --- | ---: | ---: | ---: | ---: |
| Original f49 Native | 698 | 21 | 100 | 0 |
| GPR candidate complete Native | 620 | 19 | 33 | 0 |
| Candidate eight loop | 249 | 5 | 0 | 0 |
| Candidate five loop | 173 | 5 | 0 | 0 |

The Native range is `[0x12b2480,0x12b2e20)`,2,464 bytes. Eight is
`[0x12b26cd,0x12b2af0)` and five `[0x12b2af0,0x12b2d8b)`.
All instruction bytes continuously match full ELF-section extraction.
Independent audit confirms3 width-admission+249 eight+173 five=425 ASM
instructions,32 eight lookups/PINSRB and four QWORD output stores,
20 five lookups/byte stores, original guards/refills/backedges and no extra
terminal lookup. No current-frame pointer alias hides local traffic.

All fixed CG gates pass: whole<=75, eight<=17, five<=11 explicit stack
references, conditional<=21, five output-base stack loads<=1 and no batch
calls. The historical metric counts explicit memory references; all
prologue/epilogue code is retained. These static counts are not cycle,
dynamic traffic, stack high-water or throughput measurements.

All six stages have terminal exit0:14 contract tests,14 Source controls,
12 reservoir controls,39 real native controls,13 in-place controls and
the11-step ReleaseFast probe build. The unchanged test SHA is
`a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54`.
It compares full backing/guards, Reader/positions and independent bit-level
output across geometry,6,048 resumable checkpoints,189 successful alias
layouts and2,592 alias error comparisons, including real libzstd fixtures.

## Fixed matched performance method

Candidate SHA256 is
`b3b01f51a3f25ef14922ce58c68e3209b0e808720da55d670585a0770ed0af42`;
original baseline is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Both load default upstream Make ASM-enabled libzstd1.6.0, SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`,
source `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC11.4.0,
`-O3 -DNDEBUG -march=skylake -fPIC`, `ZSTD_NO_ASM=0`.
All72 compressed wires and144 lifecycle tasks are borrowed unchanged;
the manifest retains every decoded/compressed size and hash.

Zig0.16.0 LLVM ReleaseFast targets `x86_64-linux-gnu`,
`skylake+pku+sgx`, on the recorded i7-10700K development host. Each codec
uses one thread. Cold uses `decodeFrameInto`/`ZSTD_decompress`; prepared
retains and primes `NativeFrameDecoder.decodeIntoSlice`/`ZSTD_decompressDCtx`.
Every iteration checks output length and every batch checks full bytes,
guards and unchanged inputs. No codec-owned allocation/RSS comparison is
measured. Builds finish before sampling; analysis uses CPU0, builds CPU6.

Each window runs eight balanced outer base/trial orders, three fresh children
per side, warm2/measured6 inner pairs, and100/20/1 decodes per side for
64KiB/1MiB/full. Selection minimizes combined native+reference child time.
Windows try11,2,13,4,6 and take the first sibling busy fraction<=0.01,
computed from original eight-field ticks. They never select by ratio.

The complete screen qualifies7/7 rows and preserves14 windows,672 children,
1,344 warmup pairs and4,032 measured pairs. Seven SMT rejects are SAO cold
CPU11/2/13/4, NCI CPU11 and XML CPU11/2. Both pilot and outer runner end0;
there are no codec failures, extra samples or performance-selected retries.
All3,427 watched source/input/probe/library files remain unchanged.

The four-target bootstrap uses32 fixed row/outer strata, AB/BA order,
seed0x20261214 and2,000 resamples. Median-ratio GM0.980442 and paired-log
center0.980452 remain separate. Time endpoints are inverted for throughput
CI. Uncertainty conditions on the fixed corpus and selected children.

Acceptance remains full144, whole/target GM>=1.03 with positive CI excluding
parity, both SAO conditions>=1.20, and every row>=0.98. The target gain and
confidence direction, both SAO conditions and several row floors fail.
The complete screen rejects this candidate before a full144 run.

## Next single control, not implemented

The count round trips are gone, while eight still has32 PINSRB operations
sharing XMM6. Static audit permits adding only `PXOR XMM6,XMM6` after all
eight guards and immediately before each stream's first lookup. Eight
insertions overwrite all low64 bytes, so the final qword output is independent
of the register's initial value. Four clears leave all GPRs, flags, bounds,
table, input/output pointers, lookup/store order, refill and publication intact.

The exact first-lookup/store PCs and equivalence argument are preserved.
The control is unimplemented and has no predicted benefit. It keeps all
codegen and performance gates and requires its own matched f49 comparison;
no cross-campaign ratio is used as proof.

## Offline evidence

The archive has813 members,812 indexed inputs,832,840 compressed bytes and
22,066,940 uncompressed bytes. SHA256 is
`cb986d405f2e57756bc1e72b981386c61c91f011cd9e0af7c7a73383e41987a3`.
It preserves exact root preimages/full patch, all3,316 source fingerprints,
previous whole-X1 source for the single-control diff, full code and byte-bound
instructions, independent audits, plans, all raw children/rejected windows,
commands/logs/exits and statistics. Pre-screen validation and post-screen
source/decision receipts are separate. ELF, caches, libraries and corpus
bytes are excluded. Packing checks live source and unchanged producer bytes.

Package-local replay needs only Python and archive bytes. It recomputes the
source/ASM control, complete CG scope, all children and first-qualified
windows, ticks, medians,32-strata bootstrap and final rejection. Its partial
controls retain null target/control statistics when any row is unqualified.
Independent-directory positive, negative and both `--check` CLIs end0;
all31 semantic mutations are rejected. Valid five-CPU exhaustion and
producer-failure controls are accepted with null aggregate totals.

```sh
cd docs/performance/decode/zstd-gpr-refill-20261215
sha256sum -c SHA256SUMS
python3 -I -B replay.py --check replay-result.json
python3 -I -B replay.py --negative-tests --check negative-replay-result.json
```
