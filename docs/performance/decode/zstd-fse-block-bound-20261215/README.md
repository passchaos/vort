# Zstd FSE block-width proof screen, 2026-12-15

Moving the 56-bit test to block dispatch yields **1.002771x** current
Vort throughput on four targets. The conditional 95% interval is
**[0.999952, 1.004155]**. XML 64 KiB L19 cold falls to **0.967416x**,
below the 0.98x floor. The prototype stays outside production.

| Scenario | Candidate / current Vort |
| --- | ---: |
| NCI 64 KiB L19 cold | 1.004977x |
| NCI 64 KiB L19 prepared | 1.006039x |
| SAO full L3 cold | 0.999415x |
| SAO full L3 prepared | 1.000670x |
| Dickens 1 MiB L3 prepared | 1.001501x |
| Mozilla full L3 prepared | 0.996291x |
| X-ray 64 KiB L3 prepared | 0.995394x |
| XML 64 KiB L19 cold | 0.967416x |

The per-table bound comes from each active symbol's minimum
next-state value and its extra-field width. The scan visits the
normalized symbol counts and doubles as the low-probability test
for specialized builders. FSE specs retain the metadata when
copied or reused. Native Medium, Dense and Wide dispatch once
per block using the sum of the three table bounds. The proven
path still checks the physical remaining-input limit before each
group load, and uses the ordinary reader at the stream tail.
The [census](../zstd-fse-group-width-20261215/README.md) records the
applicability of the proof on the original wires.

The ReleaseSafe command passed 13 tests, including a comparison
of the calculated bound with materialized tables, the 56/57-bit
boundary, a missing bound and the cached metadata copy. The
ReleaseFast probe built. All **144 original wire/lifecycle cases**
passed byte, guard and input-preservation checks. Separate debugger
runs saw two visits to proven Medium on NCI cold and reached
the 32-visit observation caps for both proven Dense and Wide on
SAO cold. Those visits are separate from the timing windows.

## Sampling and replay

The eight qualified rows retain 19 windows and **912 child reports**,
including eleven rejected SMT windows. Each window used the fixed
CPU order and 1% sibling-activity limit, eight balanced outer pairs,
three fresh children per role and two warmup plus six measured pairs
per child. Diagnostic build trees were suspended for timing and
resumed at exit.

The original compressed fixture hashes, caller-buffer lifecycles,
and pinned default-ASM libzstd 1.6.0 match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The probe uses Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread and the i7-10700K development host.
The interval conditions on observed windows and selected children.
Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-fse-block-bound-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay verifies the correctness receipts and recomputes qualified
timing windows and the aggregate from original reports. The archive
includes candidate sources, build inputs, disassembly and raw
debugger observations.
