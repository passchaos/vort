# Complete five-symbol X1 ASM screen, December 15

The complete five-symbol assembly control has **zero stack references in
its batch loop**, but the whole Native operation has **79**, exceeding the
fixed limit of 75. The unchanged eight-symbol phase has **23**, exceeding
its limit of 17. The result is **`REJECT_NO_TIMING`**: the candidate is not
adopted, no performance sampling or full144 candidate matrix is run, and the
industry-best Zstd decoder objective remains active.

| Complete static scope | Instructions | Conditional branches | Explicit stack references | Table word loads / byte stores |
| --- | ---: | ---: | ---: | ---: |
| Frozen f49 Native baseline | 698 | 21 | 100 | 52 / 52 |
| Candidate complete Native | 698 | 21 | 79 | 52 / 52 |
| Candidate eight loop | 289 | 5 | 23 | 32 / 32 |
| Candidate five loop | 177 | 5 | 0 | 20 / 20 |

These are static instruction counts, not cycle samples, dynamic memory
traffic, measured stack high water or decoder throughput. Byte-store
counts include the original eight-phase temporary stores; they are not
a count of final decoded bytes. The complete candidate is 2,798 bytes,
compared with 2,919 baseline bytes.

## Candidate and preserved contracts

The isolated sparse worktree starts from
`2e79b25e672585eaf51a1e6260cf10d0393fae69`, whose production source matches
`8e9f46beab8d882ebae7aa49990653bcabe65f70`. Its only source changes are
`src/zstd.zig`, the new 117-line `huffman_full_five_asm.zig` module, and the
new 696-line independent contract test module. The frozen baseline has
3,314 source/tools/build fingerprints; the candidate has 3,316.

The original checked/reference implementation, initialization, eight-phase
body and final Reader publication remain verbatim. On the Linux x86_64
BMI2 target the Native wrapper selects the candidate. Its assembly owns
the original output guard, four independent input lower bounds, twenty
count-high lookup/store/consume operations in symbol-major order, four
refills in stream order and the unconditional backedge. The last symbol
does not issue another lookup. Live bits, input cursors and output cursors
stay in fixed GPRs; XMM1..5 hold immutable bounds and XMM0 holds a refill
temporary. The memory clobber preserves surrounding loads and stores.

The Source borrowed-table four-stream path also calls the shared Native
wrapper and uses this candidate on the supported target. It remains part
of the correctness scope; no blanket lookup/input/output `noalias` is added.
The portable/WASM and X2 paths retain their original implementations.

The test module compares full backing buffers, guards, Readers and positions
with the unchanged implementation and an independent bit-by-bit oracle.
It retains canonical geometry and real libzstd fixtures and adds 6,048
resumable five/eight checkpoint states, 189 successful alias layouts and
2,592 alias error comparisons. Widths 7/8/11 and independent stream offsets
6/7/8/13/14/15/28/29/56 exercise refill and phase boundaries. Truncation,
marker/corrupt input, partial output and complete error backing remain exact.

## Terminal validation and exact machine scope

All runs use Zig 0.16.0, `x86_64-linux-gnu`, `skylake+pku+sgx`, CPU6 and
`-j1`, with isolated local/global caches. Static analysis and archive work
use CPU0. These stages have actual terminal exit 0:

| Stage | Mode | Tests / build steps |
| --- | --- | ---: |
| New whole-five contracts | ReleaseSafe | 14/14 tests, 5/5 steps |
| Source borrowed-table controls | ReleaseSafe | 14/14 tests, 5/5 steps |
| Reservoir reference controls | ReleaseSafe | 12/12 tests, 5/5 steps |
| Real upstream native controls | ReleaseSafe | 39/39 tests, 5/5 steps |
| In-place/disjoint controls | ReleaseSafe | 13/13 tests, 5/5 steps |
| Comparison probe build | ReleaseFast | 11/11 steps |

The frozen f49 probe SHA256 is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
The candidate SHA256 is
`aae359c352784279a0bdf4bfb76b180f5e257b08e067a3f013d29943e057124f`.
The Native range is `[0x12b2480,0x12b2f6e)`, with the eight loop at
`[0x12b26e0,0x12b2b83)` and the five loop at `[0x12b2c1b,0x12b2ed2)`.
The five backedge is the actual unconditional jump at `0x12b2ecd`.

`nm` and the ELF section bytes bound the entire Native function, including
prologue, initialization, original eight phase, ASM constraint setup and
handoff, refill, backedge and final publication. Every disassembled
instruction's bytes cover and equal the full extracted function bytes.
The independent static audit reproduces the complete/five/eight counts
from the frozen ELF and confirms the five instruction sequence and four
guards. No current-frame address escapes through another pointer; the
final indirect publication restores caller Readers/positions pointers.
Thus the 79 explicit references account for all identified local frame
accesses. Implicit push/pop operations are part of the retained full code;
the historical gate metric counts explicit memory references.

The fixed gates remain five/eight stack references at most 11/17, whole
operation at most 75, conditional branches at most 21, five output-base
stack loads at most one, no batch-loop calls, and twenty original five
lookup/store operations. The eight and complete stack gates fail. No
scope reduction, follow-up variant or benchmark retry follows.

## Preservation and next investigation

The archive retains true baseline preimages, the complete three-file patch,
candidate source, both full code/ASM/nm records, byte-bound instruction
lists, fixed plan, independent audit and every stage's command/log/exit.
It also retains two preflight tooling failures separately: primitive-name
shadowing in the initial AST check and an unfiltered source inventory that
included 141 historical Python bytecode caches. They are not functional
RED results. The inventory repair excludes `__pycache__`/`.pyc`, and the
corrected candidate source is identical throughout all terminal stages.

Space recovery is recorded: only regenerable `cache/o` directories from
two terminal historical gate builds were reclaimed. Their parent installs,
all frozen probes, libraries, inputs and evidence remain available. No ELF,
object, shared library, input corpus or cache is bundled.

The next hypothesis is **unimplemented**: one complete original
eight-then-five X1 ASM control that keeps shared cursors/bits/bounds across
both phases. Eight must remain stream-major, with all eight symbols decoded
before its stream store; five must retain its original symbol-major order.
Original width admission, four independent bounds, five/eight checkpoints,
refill order and one final Reader publication remain required. All codegen
gates stay fixed. Subsequent adoption still requires the full144 matched
matrix, whole/target GM at least1.03 with CI excluding parity, both SAO
cold/retained rows at least1.20 and every row at least0.98. No performance
benefit is predicted from this static screen.

The latest measured public caller-buffer gap remains the separate
[complete default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md),
which records Vort/reference GM0.828242. This untimed candidate does not
change that measured result.

## Offline replay

`raw.tar.xz` has62 members,61 indexed inputs,502,704 compressed bytes and
7,389,352 uncompressed bytes. Its SHA256 is
`797df9ca3da80f665143860af3cdedbb7679910b3047a6b48f0e5d7a9695461e`.
`preservation.json` binds every member. Packing verifies live candidate
source, then checks that all producer files retain their hashes after archiving.

The package-local Python replay uses only archive bytes and local helpers,
with no ELF, original worktree, cache, Zig or corpus dependency. It verifies
source preimages and patch reconstruction, instruction bytes and complete
loop scopes, terminal stage receipts, fixed rejection gates, source and
alias invariants, and the unimplemented next-plan status. The published
outputs retain semantic mutation tests and independent-directory receipts.
The independent copy's positive, negative and both `--check` CLIs finish
with exit0; all17 semantic mutations are rejected.

```sh
cd docs/performance/decode/zstd-huf-full-five-asm-cg-20261215
sha256sum -c SHA256SUMS
python3 -I -B replay.py --check replay-result.json
python3 -I -B replay.py --negative-tests --check negative-replay-result.json
```
