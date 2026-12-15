# Medium sequence bit window, 2026-12-15

Retaining the normalized input bits across Medium sequence groups
slowed both NCI 64 KiB L19 target rows. Target throughput geomean was
**0.985357x** current Vort (95% bootstrap interval **[0.983112, 0.987296]**)
and **0.832038x** the original packed Medium executable in a separate,
direct A/B (interval **[0.831521, 0.835100]**). The six controls against
current Vort reached a **1.001034x** geomean. The candidate did not
advance to the full matrix.

| Scenario | Candidate / current Vort | Candidate / packed Medium |
| --- | ---: | ---: |
| NCI 64 KiB L19 cold | 0.986301x | 0.835130x |
| NCI 64 KiB L19 prepared | 0.984415x | 0.828957x |
| SAO full L3 cold | 1.009690x | |
| SAO full L3 prepared | 1.000578x | |
| Dickens 1 MiB L3 prepared | 0.999178x | |
| Mozilla full L3 prepared | 0.995208x | |
| X-ray 64 KiB L3 prepared | 0.999875x | |
| XML 64 KiB L19 cold | 1.001728x | |

The delta starts from the exact [packed Medium patch](../zstd-medium-packed-symbol-pilot-20261215/README.md)
and retains up to 56 proven input bits when the encoded sequence bytes and
output are disjoint. Ungrouped reads discard the retained bits. All 15
ReleaseSafe contracts passed, the ReleaseFast probe built, and all 12 NCI
size, level and lifecycle combinations passed full output, unchanged input
and destination guard checks. The compiled Medium kernel grew from 2,920
to 3,193 bytes. The disassembly contains 142 and 170 explicit stack
operands respectively. These are static counts, without attribution of
timed cycles to individual instructions.

The 10 qualified rows retain all 17 windows and 816 child reports,
including the seven SMT rejections. Each window used eight balanced
outer pairs, three fresh children per side, and two warmup plus six
measured pairs per child. The first CPU with at most 1% sibling activity
qualified. Both diagnostic build trees were suspended during timing and
resumed when it ended. The pinned default-ASM libzstd 1.6.0 reference,
original compressed fixture hashes and API lifecycles match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The measurement uses Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread, and the i7-10700K development host.
The reported intervals condition on the observed windows and child
selection. Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-medium-retained-window-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay validates the original child reports, reselects windows and
recomputes both comparisons without executing a codec. The archive also
contains the two source patches, build and test receipts, and disassembly.
