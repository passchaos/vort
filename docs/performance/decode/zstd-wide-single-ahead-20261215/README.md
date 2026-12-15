# Zstd Wide single-sequence lookahead with a same-layout control, 2026-12-15

The single-sequence pipeline reaches **0.909847x** current Vort on
the four target rows with prefetch and **0.905673x** with the prefetch
instruction replaced by a NOP. The direct same-layout comparison
gives prefetch a **1.004609x** geomean and a conditional 95% interval
of **[1.002287, 1.006097]**. Both pipeline executables stay outside
production.

| Scenario | Prefetch / current | NOP / current | Prefetch / NOP |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 0.847775x | 0.838987x | 1.010475x |
| SAO full L3 prepared | 0.848923x | 0.840664x | 1.009824x |
| Dickens 1 MiB L3 prepared | 0.998394x | 0.998748x | 0.999646x |
| Mozilla full L3 prepared | 0.953725x | 0.955106x | 0.998554x |
| NCI 64 KiB L19 cold | 1.003183x | 1.006950x | 0.996259x |
| X-ray 64 KiB L3 prepared | 1.002787x | 1.006038x | 0.996768x |
| XML 64 KiB L19 cold | 0.991991x | 0.990474x | 1.001531x |

## Pipeline and control

The prototype decodes and validates the following sequence before
copying the pending one. Entropy state advances only after the next
copy fits. A declined next sequence leaves the pending copy to be
committed, followed by the original Wide executor at the declined
sequence. The original terminal reader handles the last sequence.
The pipeline requires disjoint output and encoded sequence bytes.
It prefetches a next match only when its offset is at least 4 KiB and
its source begins in committed output.

The ReleaseSafe invocation passed 13 tests, including a complete
backing and state comparison for the pending-copy fallback. The
ReleaseFast probe built and each executable passed nine original-wire
public API checks for decoded output, input preservation and guards.
A separate debugger run reached the observation cap of 128 prefetch
visits for SAO full L3 cold. The Dickens 1 MiB L3 prepared debugger
run observed zero visits.

The control replaces `0f 18 0c 11` with the single four-byte
instruction `0f 1f 40 00` at program address `0x126d7bb`. The producer
checks every binary byte outside that instruction and matches the
symbol layouts. The NOP control still executes the same admission
and address calculation. This isolates the prefetch instruction's
effect for the compiled pipeline. The compiled function contains
1,368 static instructions, 601 with explicit stack operands.
Those counts have no attribution to timed cycles.

## Sampling and replay

The seven qualified rows retain eight windows and **432** child
reports, including one rejected SMT window. A window uses the six
permutations of current Vort, prefetch and NOP, with three fresh
children per role in each order and two warmup plus six measured
pairs per child. Comparisons are rebuilt from children selected
within each triple. The first CPU with at most 1% sibling activity
qualifies. The diagnostic build trees were suspended during timing
and resumed at exit.

The test uses the same original bytes, caller-buffer lifecycles and
default-ASM libzstd 1.6.0 as the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
Both candidates use Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread and the i7-10700K development host.
The intervals condition on the observed windows and child selection.
Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-wide-single-ahead-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay validates the saved instruction bytes and original child
reports and reconstructs all three contrasts without executing a
codec. The raw archive preserves sources, build and test receipts,
the NOP control generator and exact workload identities.
