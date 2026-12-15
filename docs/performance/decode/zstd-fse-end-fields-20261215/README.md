# Zstd end-relative FSE fields, 2026-12-15

Aligning a proven group once and extracting its six fields from the
end reaches **0.987388x** current Vort throughput on the four targets
and **0.982766x** the block-width-only executable. The direct
same-window interval against the block-width executable is
**[0.981378, 0.986096]**. The end-relative variant falls to
**0.910767x** current Vort on XML 64 KiB L19 cold. Both candidates
stay outside production.

| Scenario | End-relative / current | Block width / current | End-relative / block width |
| --- | ---: | ---: | ---: |
| NCI 64 KiB L19 cold | 0.982174x | 1.005467x | 0.976834x |
| NCI 64 KiB L19 prepared | 0.972319x | 1.010494x | 0.962222x |
| SAO full L3 cold | 0.991813x | 0.995491x | 0.996306x |
| SAO full L3 prepared | 1.003516x | 1.007426x | 0.996118x |
| Dickens 1 MiB L3 prepared | 0.948873x | 1.001469x | 0.947481x |
| Mozilla full L3 prepared | 0.987813x | 0.996372x | 0.991410x |
| X-ray 64 KiB L3 prepared | 0.994078x | 0.987682x | 1.006475x |
| XML 64 KiB L19 cold | 0.910767x | 0.976793x | 0.932406x |

The candidate uses the same FSE metadata and dispatch as the
[block-width prototype](../zstd-fse-block-bound-20261215/README.md).
In a proven group it aligns the committed word once, then extracts
each field using its distance from the low end. The field offsets
depend on the symbol widths. Each extraction uses the same aligned
word. Tail groups and tables without a proof follow the original
reader. The last sequence contributes zero transition bits.

The ReleaseSafe invocation passed 14 tests, including 2,048
end-relative/forward-reader comparisons. The ReleaseFast probe
built and passed all **144 original wire/lifecycle cases** for
decoded bytes, input preservation and destination guards.
Separate debugger runs observed the three proven entry points.
XML cold made two proven Dense calls in each candidate. Those
calls establish route execution for this input.

## Sampling and replay

The eight qualified rows retain ten windows and **540 child
reports**, including two SMT rejections. Each window uses the
six permutations of current Vort, block width and end-relative
extraction, with three fresh children per role in each order
and two warmup plus six measured pairs per child. Contrasts use
selected children within each triple. The first CPU with at most
1% sibling activity qualifies. Both diagnostic build trees were
suspended during timing and resumed at exit.

The caller-buffer lifecycles, original compressed files and pinned
default-ASM libzstd 1.6.0 match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The probes use Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread and the i7-10700K development host.
The interval conditions on observed windows and selected children.
Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-fse-end-fields-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay verifies the correctness receipts and recomputes the three
contrasts from the raw reports. The archive preserves candidate
source, probe fingerprints, paired order and the XML Dense
observations.
