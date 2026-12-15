# Per-stream X1 packing reset: complete screen fails, December 15

The four-PXOR control passes correctness and all original complete-operation
CG gates but **fails the fixed seven-row performance screen**. Target GM is
**0.981506x**, with conditional throughput CI95 **[0.978940,0.982859]**;
control GM is **0.955103x**. Decision: **`REJECT_PERFORMANCE`**.
No adoption or full144 candidate matrix follows. The full industry-best
Zstd decoder objective remains active.

| Fixed row | Role | Candidate / original f49 | Conditional throughput CI95 | CPU |
| --- | --- | ---: | --- | ---: |
| SAO full L3 cold | Target | 0.972931 | [0.967255,0.975201] | 11 |
| SAO full L3 prepared | Target | 0.968021 | [0.963879,0.973387] | 2 |
| Dickens 1 MiB L3 prepared | Target | 0.995293 | [0.991540,0.998175] | 2 |
| Mozilla full L3 prepared | Target | 0.990044 | [0.986096,0.991931] | 11 |
| NCI 64 KiB L19 cold | Control | 0.989143 | [0.986604,0.990347] | 11 |
| X-ray 64 KiB L3 prepared | Control | 0.901166 | [0.900073,0.905977] | 13 |
| XML 64 KiB L19 cold | Control | 0.977432 | [0.976519,0.978982] | 4 |

These are geometric means of eight selected outer batch-median ratios,
comparing the candidate with unchanged Vort. Both sides co-time the same
default-ASM libzstd build. Earlier whole-X1/GPR candidates are not baselines,
and cross-campaign ratios are not incremental proof. The latest measured
full public matrix remains the separate [default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md),
at Vort/reference GM0.828242.

## Single control and exact contracts

The isolated sparse worktree starts at
`b78af11e80b22a6a575cf20d6b89d9df182aff10`, with production source equal to
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. Its three changed source files
are the root binding,151-line `huffman_stream_pack_reset.zig` module and
the unchanged696-line independent test module. The original reference,
initialization/publication, prepare/tails, portable/WASM and X2 paths remain
unchanged; root differs from the GPR control only by exact names.

Each stream's eight-symbol loop now starts with `PXOR XMM6,XMM6`, after all
eight guards and before that stream's first lookup. Eight PINSRB operations
overwrite all low64 bytes before its one8-byte store, so the output is
independent of the initial register contents. Clearing XMM6 changes no GPR,
flags, table, pointer, bounds, refill or publication. The only other module
change is a comment clarifying that XMM0 remains reserved in the original
clobber set. Register constraints and all clobbers are identical.

Original four independent `base+7` input guards, width<=7/eight and five
output checkpoints, count-high lookup, stream-major eight stores and
symbol-major five stores remain. Four stores precede refills0..3; guard
failure transfers directly from eight to five, with one final Reader/position
publication. GPR refill is unchanged. Source borrowed-table calls share the
Native wrapper on supported targets and remain in validation; no noalias
promise is added.

## Actual CG and terminal correctness

| Full static scope | Instructions | Conditional branches | Explicit stack references | Calls |
| --- | ---: | ---: | ---: | ---: |
| Original f49 Native | 698 | 21 | 100 | 0 |
| Candidate complete Native | 624 | 19 | 33 | 0 |
| Candidate eight loop | 253 | 5 | 0 | 0 |
| Candidate five loop | 173 | 5 | 0 | 0 |

Native is2,480 bytes at `[0x12b2480,0x12b2e30)`, eight is
`[0x12b26cd,0x12b2b00)` and five `[0x12b2b00,0x12b2d9b)`.
Every instruction byte matches complete ELF-section extraction. Independent
audit confirms3 width+253 eight+173 five=429 ASM instructions and the four
PXOR PCs at0x12b2717/0x12b27ef/0x12b28c7/0x12b299f. Eight has32 lookups,
32 PINSRB, four clears and four QWORD stores; five has20 lookups/byte stores
and machine bytes equal to the previous GPR control. There is no extra final
lookup, batch call or hidden current-frame pointer alias traffic.

All original CG limits pass: whole<=75, eight<=17, five<=11 explicit stack
references, conditional<=21, five output-base stack loads<=1 and no batch
calls. These static counts do not prove dynamic cycle or throughput gains.

All six validation stages end0:14 contracts,14 Source controls,12 reservoir
controls,39 real native controls,13 in-place controls and11 probe-build steps.
The test SHA remains
`a1af066cd5a69b4e32c344595bc97cdaaaa3babd56d632289674e7fc91d36f54`.
Tests retain complete backing/guards, bit-level oracle, Readers/positions,
6,048 resumable checkpoints,189 successful alias layouts and2,592 alias
error comparisons, including real libzstd fixtures.

## Matched performance and preserved failures

Candidate SHA256 is
`05cba3cc807bd75eba90b60c71efcc5b93c8a3e0ba76bb2d0cad2dbbea828066`;
original probe is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Both load upstream Make default ASM-enabled libzstd1.6.0,
SHA256 `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`,
revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC11.4.0,
`-O3 -DNDEBUG -march=skylake -fPIC`, `ZSTD_NO_ASM=0`.
The same72 original wires and144 lifecycle tasks are borrowed without
recompression; manifest records include every decoded/compressed size/hash.

Zig0.16.0 LLVM ReleaseFast targets `x86_64-linux-gnu`,
`skylake+pku+sgx`, on the recorded i7-10700K development host. One codec thread
is used. Cold is `decodeFrameInto`/`ZSTD_decompress`; prepared retains and
primes `NativeFrameDecoder.decodeIntoSlice`/`ZSTD_decompressDCtx`.
Every iteration checks output length; each batch checks full bytes, guards
and unchanged inputs. No codec-owned allocation/RSS comparison is measured.
Builds finish before sampling; observer work uses CPU0 and builds CPU6.

Each window runs eight balanced base/trial orders, three fresh children per
side, warm2/measured6 inner pairs and100/20/1 decodes per side for
64KiB/1MiB/full. Child selection minimizes combined native+reference time.
Windows try11,2,13,4,6 and take the first sibling busy fraction<=0.01 from
original eight-field ticks. No selection uses the performance ratio.

The run qualifies7/7 rows and preserves14 windows,672 child reports,
1,344 warmup and4,032 measured pairs. Seven SMT rejects are SAO prepared
CPU11, Dickens CPU11, X-ray CPU11/2 and XML CPU11/2/13. Pilot and outer
runner end0; no codec failure, qualified-row replacement or extra retry occurs.
All3,427 watched source/input/probe/library files remain unchanged.

Bootstrap uses32 fixed target row/outer strata, AB/BA order, seed0x20261214,
2,000 resamples. Median-ratio GM0.981506 and paired-log center0.980851 are
separate. The time interval is inverted to throughput. Uncertainty conditions
on fixed rows and selected children, not host-to-host or selection uncertainty.

Acceptance remains full144, whole/target GM>=1.03 with positive CI excluding
parity, both SAO conditions>=1.20, every row>=0.98. The target gain/confidence,
both SAO conditions and several row floors fail, rejecting the candidate
before a full144 run.

## Coverage audit and next evidence

A bounded read-only audit checked submitted documents and exactly three
directly cited historical records, preserved with hashes. The two-wire
census has static SAO widths9×228/10×76/11×2 and Dickens widths11×8, from
the f49-equivalent production epoch and the same wire bytes. The older NCI
diagnosis reports width9/four streams. These static widths fail the eight
width condition; they are not current runtime hit counts.

The inspected X-ray profile is from170c8b2/December14 and maps only the
whole Native function. X-ray, Mozilla and XML tree widths/eight hits remain
missing in the inspected records. The72-wire D/W route census has no
per-wire eight admission/count, and samples.json has names/SMT/data hashes
without loop IPs. Original annotation archives were not exhaustively scanned.

Four-stream labels, synthetic eight contracts and successful output checks
do not establish real execution coverage. No claim is made that PXOR never
executed or had no effect. The next plan is **unimplemented**: bind samples
to matched ELF/loop ranges and supplement fixed7/72wire widths, full admission
and actual8/5 execution coverage before selecting another kernel. Stop
microvariant retries until this evidence exists. All acceptance gates remain.

## Offline preservation

The archive has818 members,817 indexed inputs,1,015,376 compressed bytes and
22,975,461 uncompressed bytes. SHA256 is
`6ed57003c26744bdd9f2b96e08729ab563cf0c3d251cc59d0e604c1c892357fd`.
It includes true source preimages/full patch,3,316 fingerprints, prior GPR
source, all code/byte-bound instructions, audits, plans, raw children and
rejected windows, commands/logs/exits and statistics. Pre-screen validation
and post-screen source/decision receipts are separate. ELF, libraries,
caches and corpus bytes are excluded. Space reclamation retained all frozen
inputs, source and reports and removed only a terminal historical object cache.

Package-local replay uses only Python/archive bytes and recomputes full
source/CG/packing, all children, selection/ticks, medians/bootstrap and fixed
rejection. Partial results retain null target/control totals and cannot advance.
Independent-directory positive, negative and both `--check` CLIs end0;
all33 semantic mutations are rejected. Two producer-failure partial controls
retain null aggregates and every recorded child/window.

```sh
cd docs/performance/decode/zstd-stream-pack-reset-20261215
sha256sum -c SHA256SUMS
python3 -I -B replay.py --check replay-result.json
python3 -I -B replay.py --negative-tests --check negative-replay-result.json
```
