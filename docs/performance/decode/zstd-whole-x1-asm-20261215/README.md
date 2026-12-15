# Whole X1 eight/five ASM: complete screen regresses, December 15

The candidate passes the original complete-operation codegen and correctness
gates but **regresses the fixed seven-row performance screen**. Target GM is
**0.953671x**, with conditional throughput CI95 **[0.951233,0.955427]**;
control GM is **0.927357x**. The decision is **`REJECT_PERFORMANCE`**.
No adoption or full144 candidate matrix follows. The industry-best Zstd
decoder objective remains active.

| Fixed row | Role | Candidate / frozen f49 | Conditional throughput CI95 | Selected CPU |
| --- | --- | ---: | --- | ---: |
| SAO full L3 cold | Target | 0.931366 | [0.925075,0.934479] | 2 |
| SAO full L3 prepared | Target | 0.926058 | [0.922466,0.933237] | 11 |
| Dickens 1 MiB L3 prepared | Target | 0.992560 | [0.987401,0.995533] | 11 |
| Mozilla full L3 prepared | Target | 0.966227 | [0.962972,0.968119] | 11 |
| NCI 64 KiB L19 cold | Control | 0.994517 | [0.989465,0.995542] | 11 |
| X-ray 64 KiB L3 prepared | Control | 0.838690 | [0.833256,0.839824] | 2 |
| XML 64 KiB L19 cold | Control | 0.956154 | [0.954104,0.956871] | 13 |

These compare candidate Vort with unmodified Vort, with the same default-ASM
reference co-timed inside every child. They are not candidate/libzstd ratios
and are not divided by historical fast-C or ASM campaigns to infer a gain.
The complete [default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md)
remains the latest measured public caller-buffer gap, at Vort/reference
GM0.828242; this rejected screen does not update that full-matrix ranking.

## Shared original phases and static acceptance

The isolated sparse worktree starts from
`57e152315dc4deb68ad0c7febf261b2ab974ceb3`, with production source identical
to `8e9f46beab8d882ebae7aa49990653bcabe65f70`. Its three changed source files
are the root binding, a150-line `huffman_whole_x1_asm.zig` kernel, and the
reused696-line independent test module. Baseline/candidate source inventories
contain3,314/3,316 files, with exact preimages and a complete three-file patch.

The Linux x86_64 BMI2/SSE4.1 path keeps shared bits/input/output registers
across the original eight-then-five phases. Width<=7 admits eight; each
stream's eight lookups and consumes precede its one8-byte store. Four stream
stores finish before refills0..3. Any eight guard failure enters the original
five guard with the same state. Five retains20 symbol-major lookup/store
operations. Both phases keep four independent input lower bounds, original
output checkpoints, count-high entries, refill order and no extra terminal
lookup. Only the final exit converts and publishes Readers/positions.

Original initialization, reference implementation, portable/WASM routing,
four-stream prepare/tails, SourceHuffmanCodec and X2 selection remain intact.
Borrowed-table Source calls the shared Native wrapper on supported targets;
it is included in validation. No blanket lookup/input/output noalias is added.

| Complete static scope | Instructions | Conditional branches | Explicit stack references | Calls |
| --- | ---: | ---: | ---: | ---: |
| Frozen f49 Native | 698 | 21 | 100 | 0 |
| Candidate complete Native | 628 | 19 | 33 | 0 |
| Candidate eight loop | 253 | 5 | 0 | 0 |
| Candidate five loop | 177 | 5 | 0 | 0 |

The whole Native function is2,520 bytes at `[0x12b2480,0x12b2e58)`;
eight is `[0x12b26cd,0x12b2b0c)` and five `[0x12b2b0c,0x12b2dc3)`.
Every instruction byte covers and matches the extracted full function.
Independent ELF/nm/ASM audit verifies the3 width-admission instructions,
253 eight and177 five instructions. Eight has32 lookup/PINSRB operations
and four QWORD stores for32 logical output bytes; five has20 lookups and20
byte stores. No current-frame pointer alias hides additional local traffic.

All predeclared gates pass: whole<=75, eight<=17, five<=11 explicit stack
references, conditional<=21, five output-base stack loads<=1 and no batch
calls. The historical stack metric counts explicit memory references;
implicit push/pop operations remain in the full code. Static instruction
counts and smaller code do not establish cycle or throughput gains.

## Terminal correctness and matched lifecycle sampling

All final stages have terminal exit0:14 contract tests,14 Source controls,
12 reservoir controls,39 real native controls,13 in-place controls, plus
the11-step ReleaseFast probe build. Tests compare complete backing/guards,
Reader state and positions with the unchanged implementation and a bit-level
oracle. They retain canonical geometry and real libzstd fixtures, including
6,048 resumable checkpoints,189 successful alias layouts and2,592 alias
error comparisons. Original store and error backing behavior is required.

Candidate SHA256 is
`f96107fc723349271192c92b323d48fa6049249a39847362a7e1341c96fc726b`;
the unchanged baseline probe is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Both explicitly load libzstd1.6.0's upstream Make ASM-enabled build,
SHA256 `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`,
source `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC11.4.0,
`-O3 -DNDEBUG -march=skylake -fPIC`, `ZSTD_NO_ASM=0`.
All72 original Zstd wires are borrowed without recompression. The frozen
manifest retains every input/wire size and hash and all144 lifecycle tasks.

Zig0.16.0 LLVM ReleaseFast targets `x86_64-linux-gnu`,
`skylake+pku+sgx`, on the recorded i7-10700K development host. Each codec
uses one thread. Cold is `decodeFrameInto`/`ZSTD_decompress`; prepared is
retained `NativeFrameDecoder.decodeIntoSlice`/`ZSTD_decompressDCtx` with
priming. Full length is checked every iteration, and full bytes, guards and
unchanged inputs are checked per batch. Builds finish before sampling;
observer/static work uses CPU0 and builds use CPU6.

Each window has eight balanced outer base/trial orders and three fresh
children per side, each with warm2/measured6 native/reference pairs. Batch
counts are100/20/1 for64KiB/1MiB/full. Each side selects the child with the
lowest combined native+reference measured time. Selection never minimizes
the ratio. Windows try11,2,13,4,6 in order, accepting the first sibling busy
fraction<=0.01 from original eight-field ticks; all rejected windows remain.

The complete run qualifies7/7 rows and retains11 windows,528 children,
1,056 warmup pairs and3,168 measured pairs. Four SMT rejects are SAO cold
CPU11, X-ray CPU11 and XML CPU11/2. `pilot.exit` and the outer runner both
end0, with no codec failure or performance-selected retry. No additional
sampling or qualified-row replacement occurs.

The four-target aggregate resamples measured inner pairs within32 selected
row/outer strata and AB/BA order, seed0x20261214,2,000 resamples. GM of selected
batch medians0.953671 and paired-log center0.953291 are separate estimators.
The time interval is inverted to throughput endpoints. These intervals
condition on the fixed corpus and selected children, not host-to-host or
selection uncertainty. Co-timed libzstd ratios are preserved as controls;
they do not normalize the native ratios into another claimed result.
No codec-owned allocation/RSS or stack high-water comparison is measured.

The fixed acceptance remains full144, whole/target GM>=1.03 with CI excluding
parity, both SAO cold/prepared>=1.20, and every row>=0.98. The target GM,
confidence direction, both SAO conditions and several row floors fail.
The complete filter rejects the candidate before a full144 run.

## Bounded follow-up audit and next control

The only direct Native caller, `decodeLargeFourStreamHuffmanNative`, has
identical2,670-byte code in both executables, SHA256
`fd9198305dd77dff7f79753657f78599b330680dbbb714fc9b2e867d13e5e93e`.
Its599 instructions,184 explicit stack references and call at0x12b1e67
are unchanged. The hypothesis of new spill/reload code at that direct
caller boundary is falsified.

Within each new batch,13 GP/XMM MOVQ transfers include five bounds reads
and four ctz saves/restores. Eight additionally has32 PINSRB operations
on the same XMM6, producing a register dependency chain across streams.
Refill's low-three-bit mask leg adds a GP/XMM round trip; its address leg
does not depend on those moves. Legacy/VEX setup is present, but dirty-upper
state and a transition penalty are not proven. None of these static facts
is treated as causal attribution of the measured regression.

The next single control is **unimplemented**: after BSF, use the now-dead
bits GPR as the byte-count temporary and retain the remainder in RAX before
reloading bits. It removes the eight identified ctz round-trip instructions
per batch without new registers, table/packing/guard changes, clobber changes
or another publication. Its performance must be measured independently
against f49 with the same safety and complete-matrix gates.

## Offline preservation and replay

The archive has661 members,660 indexed inputs,904,376 compressed bytes
and18,832,869 uncompressed bytes. Its SHA256 is
`60f9b8a1fdcca135d9f93b4f75111f00836537531132d188918563d211ff9cbe`.
It retains source preimages/full patch, all code and byte-bound instructions,
static approval/freeze plans, all child reports and rejected windows,
commands/logs/exits, aggregates and follow-up audit. `final-verification.json`
is the pre-screen correctness receipt; post-screen source and decision
records bind the completed measured run. ELF, libraries, caches and corpus
bytes are excluded. Packing verifies live source and preserves every record.

Package-local replay needs only Python and archive bytes. It recomputes
source reconstruction, complete CG scopes and packing, every child and
selected window, tick qualification, medians and bootstrap statistics,
fixed rejection gates and the unimplemented follow-up. Published CLI
receipts and semantic mutation results are included separately.
Independent-directory positive, negative and both `--check` CLIs end0;
all18 semantic mutations are rejected.

```sh
cd docs/performance/decode/zstd-whole-x1-asm-20261215
sha256sum -c SHA256SUMS
python3 -I -B replay.py --check replay-result.json
python3 -I -B replay.py --negative-tests --check negative-replay-result.json
```
