# Parser-proven compressed FSE reader: completed screen, below gates

The candidate remains **unadopted** after a complete fixed seven-row screen.
Four-target throughput GM is **1.0169691836223318x**, with conditional CI95
**[1.0139406808351443, 1.018549568481789]**. Controls reach
**0.9999488660446855x**, and every qualified row clears 0.98x. The result fails
the original 1.03x target GM and both 1.20x SAO gates, so no full144 run starts.

| Qualified row | Candidate / frozen Vort f49 | CPU |
| --- | ---: | ---: |
| SAO full L3 cold | 1.0303717693848127 | 13 |
| SAO full L3 retained | 1.0335152766846300 | 11 |
| Dickens 1 MiB L3 retained | 1.0013116422467920 | 2 |
| Mozilla full L3 retained | 1.0031157627352216 | 11 |
| NCI 64 KiB L19 cold control | 0.9938567249717740 | 11 |
| X-ray 64 KiB L3 retained control | 1.0102212668194820 | 11 |
| XML 64 KiB L19 cold control | 0.9958480770399014 | 13 |

These ratios compare candidate Vort with unmodified Vort, not with libzstd.
No earlier count-low, grouped, short-copy or phase-boundary candidate is used
as the baseline or adopted as a prerequisite.

## New execution boundary

The independent sibling worktree
`/home/passchaos/project-z/vort-zstd-parser-proven-fse-20261215` starts from
`8e9d9e6`, with production src/tools/build equal to
`8e9f46beab8d882ebae7aa49990653bcabe65f70`.

A 96-line private module executes the existing Generic split body with an
inline ordinary FSE reader. The production owner records that the three
original table modes were compressed before resolving Repeat. Workspace hits
carry the same proof because the workspace stores only non-Repeat specs.
Initial states are read at the validated accuracy logs. A complete normalized
table guarantees `next_state + [0, 2^state_bits-1] < table.len`, preserving
that bound throughout the sequence loop.

Only this parser-owned x86_64 boundary bypasses the three repeated checked
symbol-index lookups. Other modes, Repeat-derived tables, other architectures
and arbitrary private Specs keep the original checked Generic reader.
The original Generic/readMode bodies, Spec/State/table ABI and table builder
remain unchanged. No grouped reader, symbol-word/layout, noalias promise,
copy kernel, allocation, capacity, format or retention-flag behavior is added.

Reader primitive order remains LL/OF/ML symbols, OF/ML/LL extra bits, checked
length additions, repeat-offset resolution, remaining decrement, LL/ML/OF
transitions, and final expectEnd. Literal and match copies retain their exact
backing writes. The private len1/next1 error continues to occur on the second
sequence through the old entry; there is no eager whole-table rejection.

## Generated code and correctness

The new reader is inlined into one 3,017-byte fresh Generic function. It has
750 instructions, 73 conditional branches, 129 stack references and 16 static
call sites. It contains no readModeSequence call; all 73 branch source mappings
are preserved and none belongs to a symbol lookup conditional. Existing
memcpy and mem.swap callbacks remain. The original Generic and shared reader
are still compiled: 1,210/2,293 bytes, 283/599 instructions, 25/73 conditional
branches and 62/55 stack references. Their static sums are not dynamic counts
or a claim that the complete binary shrank.

ReleaseSafe contracts finish **14/14**, reservoir controls **12/12**, real
native controls **39/39**, Source controls **14/14** and in-place controls
**13/13**. The ReleaseFast public probe finishes **11/11 steps**, all exit 0.
Tests compare complete backing/guards/written, reader bytes and bit progress,
FSE states, repcodes, remaining count, immutable Spec and full Frame fields.
They include parsed full tables, high initial states, zero transition bits,
LL/ML 16-bit and OF 31-bit extras, truncation/extra bits, repeated errors,
capacity errors, invalid matches and legacy private tables.

The functional public fixture uses pinned libzstd1.6.0 level3, with independently
generated 28,322-byte plaintext, a 10,390-byte wire, 12,230 literals, 368 sequences,
four Huffman streams and mode0xa8. Full-byte reference decoding, SHA bindings
and the complete reproduction program are retained. Cold and three retained
public calls use a dedicated test disable flag for the old Generic path.
The final counter increments only after the new kernel successfully completes.
The existing dense/sparse fixture remains separately attributed.

The original root Error alias AST ambiguity, first 13/14 contract run, direct
runner and all sources are preserved. The test helper had returned an error
value as an error union; its optional cast was corrected. OF31 uses base
0x7fff_fffd, giving maximum offset0xffff_fffc, which fits usize32. The earlier
0xffff_fffd/overflow expectation was corrected without reducing buffer/state
comparison. Intermediate entry-counter 14/14 receipts are also preserved;
final success-counter tests and production kernel source are distinct records.

## Fixed sampling and limits

The screen retains **12 windows / 576 children / 7 qualified / 5 SMT rejects**,
including 1,152 warmup and 3,456 measured pairs. SAO cold CPU11/2, Dickens CPU11
and XML CPU11/2 exceed the unchanged 1% sibling limit. Each row selects the
first qualified CPU in11,2,13,4,6 order. No performance-selected retry occurs.

Every window has eight outer AB/BA rounds, three children per side, two warmup
and six measured native/reference pairs. Batch counts are100/20/1 for64KiB/
1MiB/full. Selection minimizes combined native and reference child duration,
retaining every draw, raw eight-field sibling ticks and before/after host data.
The four-target 32-strata paired log bootstrap has seed0x20261214 and2,000
resamples. Its time interval is inverted for throughput. The selected-median
GM differs from the bootstrap center; both predefined estimators are retained.

Cold uses decodeFrameInto / ZSTD_decompress; retained uses
NativeFrameDecoder.decodeIntoSlice / retained ZSTD_decompressDCtx. Same frozen
Silesia plaintext and compressed wires; Zig0.16.0 ReleaseFast, LLVM backend,
x86_64-linux-gnu, skylake+pku+sgx, i7-10700K, one codec thread. Builds finish
before sampling; observer/analysis CPU0. No new codec allocations/RSS or stack
high-water measurement is claimed. Full144, whole/target GM>=1.03, CI excluding
parity, both SAO>=1.20 and every row>=0.98 remain required.

## Matched reference-path evidence

The same six fixed SAO cold/retained profiles preserve85,238 samples. New
MMAP decoding preserves all original sample tuples and converts every libzstd
IP using its recorded load bias. All1,159 unique library PCs are symbolized
with a same-source -g companion: every executable section has identical
address, size and bytes to the pinned library. The debug library is used only
for source mapping. The original perf data remains in the nested parent archive.

All six draws actually enter HUF's fast C loop. Its library-self share is
35.758%–37.974%; ZSTD_decompressBlock_internal is50.700%–52.686%. The projected
sequence-field share is32.816%–33.964% of each library's own self periods.
These denominators are not divided by native shares to infer causal cycles
or a speedup. Native LBR records link all7,755 readMode samples directly to
GenericSplit at0x12b697d; the matched wire has306 fresh compressed triplets.
This is sampled caller evidence, not an inferred total execution count.

Original CMake compile commands explicitly contain **ZSTD_DISABLE_ASM**. The
fixed reference remains libzstd1.6.0 SHAff67de..., source01b7154f..., GCC11.4,
-O3 -DNDEBUG -march=skylake, PIC, legacy disabled. The default ASM-enabled
build requires a separate matched reference lane for the full industry-best
objective; no ratios from different builds are mixed here.

The [default Make ASM preparation](asm-reference-preparation/README.md) now
builds the same source revision successfully, with library SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.
The linked X1/X2 dispatchers point to actual ASM loop symbols. Complete
compiler/link commands and macro evidence are preserved. This preparation
runs no codec or benchmark; its Make flags are recorded independently and it
does not replace the fixed fast-C library in any result above.

## Replay and preserved scope

```sh
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py --check replay-result.json
taskset -c 0 python3 -I -B replay.py --negative-tests --check negative-tests.json
```

raw.tar.xz preserves source/patch/3,318 identities, all initial and final
validation, generated code, tools, every child and rejected window, statistics,
matched reference IP/source evidence and the nested original profile. It omits
ELF libraries/executables and caches. First-generation packaging is separately
retained; the second generation only adds exact ELF header evidence and source
classification rules. Original inputs remain unchanged.

The performance increment is rejected. The complete Zstd leadership goal stays
active; production is unchanged. Next work should establish the matched
ASM-enabled reference baseline before selecting another implementation.

Independent-directory positive and negative CLI checks complete with exit 0.
All **19 candidate + 10 reference = 29** resealed semantic mutations are rejected.
The first replayer loading failure came from a 16 MiB per-member bound against
the preserved 29 MiB parent summary; its source/command/log/exit are retained
under initial-archive-bound. The final 32 MiB member bound keeps the same total
unpacked limit, safe paths and hashes. Raw evidence and performance gates are
unchanged. Package-local helpers need no historical checkout, ELF or cache.
