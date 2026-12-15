# Zstd original packed Medium with OF256, 2026-12-15

The combined candidate reaches **1.182619x** current Vort on the two NCI
targets, with conditional paired-log CI95 **[1.180079,1.184331]**.
It reaches **0.995981x** original packed in the same windows, with CI95
**[0.994375,0.997684]**. NCI cold/prepared gains **1.173117x/1.192198x**
remain below each-target1.20x. The candidate stays outside production.

| Scenario | Packed OF256 / current | Original packed / current | Packed OF256 / original packed |
| --- | ---: | ---: | ---: |
| nci 65536 19 cold | 1.173117x | 1.180975x | 0.993346x |
| nci 65536 19 prepared | 1.192198x | 1.193843x | 0.998622x |
| sao full 3 cold | 0.998037x | 1.001403x | 0.996639x |
| sao full 3 prepared | 1.006546x | 1.010060x | 0.996521x |
| dickens 1048576 3 prepared | 0.998788x | 1.002036x | 0.996759x |
| mozilla full 3 prepared | 1.006363x | 1.003854x | 1.002499x |
| x-ray 65536 3 prepared | 0.990307x | 0.993409x | 0.996877x |
| xml 65536 19 cold | 1.000588x | 0.998536x | 1.002055x |

The candidate applies the exact original packed patch, then modern OF256
capacity and its required type bridges. LL/ML remain512 states and all
SequenceSymbol fields/layout remain8 bytes. Two DenseExecuteSupport accessors
now accept generic table pointers and call the same word/entry methods;
there are no OF pointer casts, state masks, extra table copies or new field
extraction/order changes. Legacy table capacity and cache policy are unchanged.

The actual native kernel remains **2,920 bytes** in both executables.
OF copy constant changes0x1010->0x810 and state publication0x3054->0x2854;
stack reservation changes0x3158->0x2958, saving2,048 bytes. The OF layout
contracts confirm workspace56,344->48,152 bytes and spec/state reductions of
2,048 bytes. These are layout and emitted-code facts, not throughput gains
or dynamic copy-count measurements.

Original packed Medium contracts passed **15/15 tests,5/5 steps**; OF256
accessor/normalization/layout contracts passed **15/15,5/5**. The high-state
matrix includes OF255/253, LL511/509 and ML510/508, plus truncation, surplus
bits, OutputTooSmall and continuation/retention variants. Whole backing,
State and FrameState match the retained reference. ReleaseFast public probe
passed11/11 steps and all **144 original wire/lifecycle cases** passed decoded
bytes, input preservation and destination guards.

The initial compile rejected the two fixed512 pointer parameters. The
corrected generic parameters preserve direct borrowing; failure and final
success receipts remain in the archive. Exact-entry debugger runs observed
2/3 combined native calls for NCI cold/prepared (2/3 decodes), and zero for
SAO full cold/XML cold. Debugger runs were separate from throughput sampling.
No full-library/cross-platform or full144 performance candidate gate was run
after each-target performance rejection.

The complete screen retains **14 windows/756 children**, eight qualified
scenarios and six SMT rejections. Each window uses all six permutations of
current, original packed and combined, three fresh children per role/order,
two warmup and six measured pairs. The first CPU with sibling activity<=1%
from11,2,13,4,6 qualifies. NCI cold qualifiesCPU13, preparedCPU2; SAO coldCPU2,
XML CPU13, and the other controlsCPU11. The owned full-gate compiler tree
was suspended during timing and resumed on terminal exit.

Controls reach1.000090x current and0.998555x original packed; every control
stays>=0.98x current. Point estimates use selected child medians; intervals
use paired-log samples conditional on observed windows/children, without
corpus/ASLR selection uncertainty. The original3%/CI/20%-each-NCI/control-floor
and full144 performance gates remain unchanged. Prior OF-only results are
not combined arithmetically with this same-window increment.

Original compressed files, caller-output cold/prepared lifecycle,
Zig0.16.0 LLVM ReleaseFast, x86_64-linux-gnu skylake+pku+sgx and one codec
thread match the [default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md).
Host:i7-10700K. Competitor:default-ASM libzstd1.6.0 upstream
01b7154f1172432f8abe9b3bb9909e14a1176b7d, SHA256
8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b.
Pinned library bytes are archived for independent hash verification. Peak
RSS, true stack high-water and full-library resource gates are outside this
rejected screen.

```sh
cd docs/performance/decode/zstd-packed-of256-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

The next round needs a fresh architectural source of throughput improvement;
combining these two known changes did not remove the remaining cliff.
Generic Spec/State lifetime and mode-selection work needs a duplication audit
against the already rejected known-allFSE/grouped/parser-proven experiments
before implementation.
