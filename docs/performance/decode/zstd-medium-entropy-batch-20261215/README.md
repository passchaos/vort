# Zstd packed Medium entropy/copy staging, 2026-12-15

Separating eight raw entropy records from sequential copies reaches
**0.832255x** current Vort and **0.700965x** original packed Medium on the
NCI targets. The direct same-window packed interval is
**[0.697971,0.701599]**. All eight rows qualify; the candidate remains outside
production.

| Scenario | Entropy staging / current | Packed / current | Entropy staging / packed |
| --- | ---: | ---: | ---: |
| nci 65536 19 cold | 0.839768x | 1.192042x | 0.704478x |
| nci 65536 19 prepared | 0.824809x | 1.182576x | 0.697469x |
| sao full 3 cold | 1.006433x | 1.003806x | 1.002617x |
| sao full 3 prepared | 1.006615x | 1.002486x | 1.004118x |
| dickens 1048576 3 prepared | 0.995630x | 0.998481x | 0.997144x |
| mozilla full 3 prepared | 0.990971x | 1.006717x | 0.984359x |
| x-ray 65536 3 prepared | 0.996519x | 0.997306x | 0.999210x |
| xml 65536 19 cold | 0.996756x | 1.001149x | 0.995612x |

The private native path fills at most eight raw records containing four
usize fields and offset_bits. It then resolves offsets and copies each
record in sequence. A later entropy error is queued until earlier ready
records execute, so an earlier copy/resolver error keeps precedence.
Final expectEnd occurs before the final record becomes ready; reader/FSE/
remaining and frame state publish only after complete success, while repcode
mutations and partial output retain the original behavior. A once-per-call
input/output overlap test selects the original runImpl. Portable execution,
match history policy and literal/match copy bodies remain unchanged.

Native ReleaseSafe contracts passed **16/16 tests,5/5 steps**, including
counts1/7/8/9/15/16/17, one-ready-before-TruncatedFrame, early OutputTooSmall/
InvalidMatch precedence,35-byte partial output, final surplus before offset
mutation, and both pointer orders of borrowed input/output overlap. The
reference checks complete backing, guards, State and FrameState. ReleaseFast
probe build passed11/11 steps; all **144 original wire/lifecycle cases**
passed decoded bytes, input preservation and destination guards. No full
library/cross-platform or full performance-matrix candidate gate followed
target rejection.

Separate exact-entry debugger runs observed **168 fill calls per NCI
decode**, with one native call: cold336 fills/2 decodes, prepared504/3.
SAO full cold and XML cold made no calls to this Medium variant. The debugger
receipts and commands are preserved and excluded from throughput samples.

[The generated-code audit](codegen-audit.md) identifies actual additional
work: Raw320B stays on the stack, with33 payload bytes written and read per
record; Cursor56B plus ready_count8B publish at every fill,168 times per
NCI decode. Producer and consumer loops retain scalar backedges. The original
serial FSE recurrence remains. These are concrete costs consistent with the
observed regression, not a measured causal cycle decomposition.

The native function is5,505 bytes including the complete alias fallback;
fill is975 bytes. Its stack reservation0x6368 versus packed0x3158 increases
by12,816 bytes, including separate table-snapshot temporaries. That increase
cannot all be assigned to Raw320B. No abnormal XMM byte-fragment lowering was
observed. Total function size/stack references include both paths and do not
represent the hot batch alone.

The screen retains **14 windows/756 children**, eight qualifiers and six
SMT rejects. Every window uses all six permutations of current, packed and
entropy staging, three fresh children per role/order and two warmup/six
measured pairs. The first CPU with sibling activity<=1% from11,2,13,4,6
qualifies. NCI prepared qualifies CPU6 after four rejected windows; X-ray and
XML qualify CPU2. No performance-selected retry was made. The original
compiler tree was suspended and resumed using cwd/startTicks checks.

Target/current CI95 is[0.829678,0.833181], controls0.998804x. All six
controls satisfy0.98; NCI fails. Point estimates use selected child medians,
intervals use paired-log samples conditional on observed windows/children
and omit corpus/ASLR uncertainty. The20%-each-NCI/3%-target/CI/control-floor
and full144 performance gates remain unchanged. Original packed still misses
each-target20% in the same windows (1.192042/1.182576x current).

NCI cold/prepared entropy throughput relative to co-timed default-ASM
libzstd is0.533477x/0.619558x. These diagnostics do not establish whole-corpus
leadership. Original compressed files, caller-output cold/prepared lifecycle,
Zig0.16.0 LLVM ReleaseFast, x86_64-linux-gnu skylake+pku+sgx and one codec
thread match the [baseline](../zstd-default-asm-baseline-20261215/README.md).
Host:i7-10700K; libzstd1.6.0 upstream01b7154f1172432f8abe9b3bb9909e14a1176b7d,
default ASM, SHA2568e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b.
The archive includes the pinned reference library bytes for independent hash
verification. RSS and stack high-water are outside this rejected screen.

```sh
cd docs/performance/decode/zstd-medium-entropy-batch-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay checks source/patch/library/binary identities, all public receipts,
exact GDB counters, every child stdout/selection/tuple, all attempted windows
and all three contrasts. The next work should reduce register pressure or
memory locality costs without materializing raw sequence records. Combining
original packed with independently verified OF256 remains an untested
bounded candidate; it must satisfy unchanged gates before adoption.
