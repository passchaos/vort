# Zstd Generic immutable Spec / mutable State boundary, 2026-12-15

Explicit Spec/State ownership with local cursor fields reaches **1.016676x**
current Vort on four frozen targets, conditional paired-log CI95
**[1.013892,1.017675]**. SAO cold/prepared reach **1.030205x/1.035541x**;
controls reach **0.998571x**. The four-target3% and each-SAO20% gates are
not met, so this candidate stays outside production.

| Frozen scenario | Candidate / current | Qualified CPU |
| --- | ---: | ---: |
| dickens-1m-prepared | 1.000313x | 11 |
| mozilla-full-prepared | 1.001160x | 11 |
| nci-64k-cold | 1.000411x | 11 |
| sao-full-cold | 1.030205x | 2 |
| sao-full-prepared | 1.035541x | 11 |
| x-ray-64k-prepared | 1.006110x | 11 |
| xml-64k-cold | 0.989265x | 2 |

The original Generic wrapper keeps its four-stream eligibility,128KiB
Huffman staging and full literal decode before reading State. Its private
native sequence kernel now receives explicit immutable Spec and mutable
State object pointers with noalias for those proven disjoint objects.
Reader,remaining,LL/ML/OF cursor values stay local and publish through defer
on every return. Repcodes update directly in State at the original resolver
point. No borrowed input/output disjointness is promised; overlapping
reader.bytes/output tests preserve ordinary sequential reads.

The implementation retains Generic mode/index checks, ordinary bit reads,
checked length additions and LL/ML/OF transition order. Final expectEnd stays
AFTER reps and remaining update. Failed fields preserve prior reads and
successful transitions; output/copy errors expose those advances. Successful
retained frame publication still ignores retain_sequence_tables, matching
existing Generic behavior. The original pointer-based loop remains a frozen
oracle and portable implementation. There is no grouping, raw sequence array,
known-allFSE selector, parser proof or new match-copy strategy.

Native and x86-linux-gnu ReleaseSafe contracts each passed **13/13 tests,
5/5 steps**. The focused test covers full backing/guards,immutable Spec,
all State/Frame fields,counts0/1/2/9,RLE/mixed/compressed modes, every extra/
transition failure point, zero rep swap, invalid selectors, final surplus,
output/tail errors and borrowed input overwritten by literal/match copies.
Undefined State remains unread on wrapper decline/Huffman failure. Narrow
contracts exercise the unchanged portable oracle plus narrow overflow cases;
production x86_64 selects the new kernel.

The first public build ran before the test module existed and failed its
import. A test-adapter frame-start guard initially failed to apply; both
paths then exposed the missing outer check. The corrected test adapter and
final builds pass. All failure/success receipts are preserved. ReleaseFast
public probe passed11/11 steps; all **144 original wire/lifecycle cases**
passed decoded bytes,input preservation and destination guards. No full
library/cross-platform or full144 performance candidate gate followed the
performance rejection.

Exact-entry debugger observations establish **115 Generic wrapper and115
kernel calls per SAO decode** in cold/prepared lifecycles. NCI/XML cold have
zero calls. These counts use2/3 Vort decodes and are separate from throughput
sampling. Current wrapper/reader sizes are1210/2293 bytes; the candidate
wrapper/kernel are194/3896. The old reader stays2293 bytes for other users.
These code sizes do not identify causal cycle savings or true stack peak.

The complete seven-row screen retains **9 windows/432 children**, seven
qualifiers and two SMT rejects (SAO coldCPU11,XML coldCPU11). Each window
uses eight outerAB/BA pairs,three fresh children per side and2 warmup/6
measured inner pairs. The first eligible CPU from11,2,13,4,6 with sibling
activity<=1% qualifies. Both rejected rows qualifyCPU2. Original diagnostic
root tests were suspended during timing and restored at exit.

The unchanged3%/CI/SAO20%/0.98-floor/full144 performance rules apply.
Point estimates use selected child medians; intervals use paired-log samples
conditional on observed windows and selected children, without corpus/ASLR
uncertainty. Co-timed candidate/default-ASM libzstd ratios are about
0.678503x SAO cold and0.674873x prepared, so the industry-best objective
remains unachieved.

Original compressed bytes,caller-output lifecycles,Zig0.16.0 LLVM
ReleaseFast,x86_64-linux-gnu skylake+pku+sgx and one codec thread match the
[baseline](../zstd-default-asm-baseline-20261215/README.md). Host:i7-10700K.
Reference:libzstd1.6.0 default ASM,upstream01b7154f1172432f8abe9b3bb9909e14a1176b7d,
SHA2568e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b.
The archive includes reference library bytes; heap/RSS and complete-platform
resource contracts are outside this rejected screen.

```sh
cd docs/performance/decode/zstd-generic-state-boundary-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay independently checks source/patch/library/binary/asm identities,
all144 public receipts, exact kernel counts,every A/B attempt/selection/
bootstrap and co-timed reference ratios. Further work may combine this
object boundary with a separately declared mode-specific candidate; the
previous known-allFSE/grouped/parser-proven records do not cover this boundary,
but no unmeasured combination is accepted or claimed here.
