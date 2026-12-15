# Zstd X1 Huffman four-stream AVX2 gather, 2026-12-15

The vector candidate reaches **0.502944x** current Vort throughput on
the four targets. The conditional 95% bootstrap interval is
**[0.500935, 0.503584]**. Controls reach a **0.822232x** geomean. The
candidate stays outside production.

| Scenario | Candidate / current Vort |
| --- | ---: |
| SAO full L3 cold | 0.534158x |
| SAO full L3 prepared | 0.530988x |
| X-ray 64 KiB L3 prepared | 0.312556x |
| Mozilla full L3 prepared | 0.721770x |
| Dickens 1 MiB L3 prepared | 0.918197x |
| NCI 64 KiB L19 cold | 0.839964x |
| XML 64 KiB L19 cold | 0.720754x |

The experiment uses the native five-symbol loop for Huffman widths above
seven on a compile target with AVX2. A vector shift extracts four table
indices, a gather loads their dword pairs, and the low index bit selects
each 16-bit entry. The last pair lies wholly within the existing table.
Each lane advances its 64-bit bit word and accumulates the five output
bytes. The original reader refill and terminal paths handle the same
logical positions after each batch.

The 13-test ReleaseSafe command passed. The differential covers the last
table pair, five symbol steps, multiple reservoir passes, full output
backing and exact final bit and output positions. The ReleaseFast probe
built and passed nine original-wire public API checks. The linked
candidate contains five `vpgatherdd` instructions in the native
reservoir function. Separate debugger runs hit the first gather 128
times on both SAO full L3 cold and X-ray 64 KiB L3 prepared, at the
observation cap. The debugger runs are outside all timing windows.

## Sampling and replay

The first epoch obtained six qualified rows and exhausted all five CPUs
on NCI, exiting 2. A second epoch covered only that missing row and
qualified its third CPU, while retaining the original reports and
decisions. The seven rows retain 17 total windows and **816 child
reports**, including ten rejected SMT windows. Each window applies the
same CPU order and 1% sibling-activity limit, eight balanced outer pairs,
three fresh children per role, and two warmup plus six measured inner
pairs per child. The diagnostic build trees were suspended during timing
and resumed at exit.

The original compressed fixture hashes, caller-buffer lifecycles and
pinned default-ASM libzstd 1.6.0 match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The probe uses Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread and the i7-10700K development host.
The interval conditions on the observed windows and selected children.
Peak codec memory and RSS were outside the screen.

```sh
cd docs/performance/decode/zstd-huffman-vector-five-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py --check result.json
```

Replay validates each report and its qualified window, the bounded
debugger observations and the exact scope of the second epoch. The raw
archive preserves the candidate source, disassembly and build receipts.
