# Pointer-based Zstd Huffman reservoir, 2026-12-15

The pointer representation for the four-stream X1 reservoir gains **0.36%**
geometric mean across four targets. Both SAO rows gain less than 0.5%.
The candidate stays out of production under the 3% target and 20% SAO
gates. All seven rows qualify, and the control geomean is 0.999619x.

| Scenario | Candidate / original Vort | Conditional CI95 |
| --- | ---: | --- |
| SAO full L3 cold | 1.001583x | [0.997147, 1.007057] |
| SAO full L3 prepared | 1.004930x | [0.999132, 1.009659] |
| Dickens 1 MiB L3 prepared | 1.003342x | [1.001320, 1.008799] |
| Mozilla full L3 prepared | 1.004659x | [1.002755, 1.008741] |
| NCI 64 KiB L19 cold | 0.997492x | [0.995257, 1.002897] |
| X-ray 64 KiB L3 prepared | 1.003700x | [0.999101, 1.011601] |
| XML 64 KiB L19 cold | 0.997678x | [0.997561, 1.003218] |

The target bootstrap yields [1.002196, 1.006399] with 2,000 resamples,
stratified by condition, selected outer draw and measured inner order.
The interval conditions on these workloads and selected children.
The [144-row reference baseline](../zstd-default-asm-baseline-20261215/README.md)
continues to provide the Vort/libzstd gap. This experiment stops at the
seven-row screen.

The prototype keeps a cursor and lower bound as pointers within each
reverse input stream. It preserves store order, batch admission, refill
safety, and Reader publication. It passed the primitive and 14 whole-stage
contracts and built the ReleaseFast probe. The complete native kernel grows
from 698 to 711 instructions and from 100 to 110 explicit stack-address
operands. Five-symbol body operands fall from 13 to 11 while guard operands
rise from 1 to 4. The linked disassembly and symbol records are archived.

The comparison starts at `604853a` with original probe SHA256
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c` and
candidate SHA256
`81355ca305996d68c54ecd8a2220ba9689097489ce1b4113e5b2c116dcd91f63`.
Both probes co-time default-ASM libzstd 1.6.0 at revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, upstream Make with GCC 11.4.0
and `-O3 -DNDEBUG -march=skylake -fPIC`, binary SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.
Vort uses Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu,
`skylake+pku+sgx`, on one pinned i7-10700K core per child. Cold and
retained lifecycle reports record the exact APIs, compressed and decoded
bytes, and fixture hashes. The original compressed fixtures were reused.
Each batch validates decoded bytes, input preservation and output guards.
The screen makes no codec memory or RSS claim.

Each attempt uses eight balanced outer pairs, three fresh children per
side, two warmup and six measured inner pairs. Child selection minimizes
combined Vort and reference time. The first CPU with sibling activity
at most 1% qualifies. Two of nine windows fail that check. The archive
retains all 432 child reports, including failed qualification windows.
Builds were terminal before measurement.

```sh
cd docs/performance/decode/zstd-pointer-reservoir-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

The replay rechecks sample stdout, provenance, timings, child/CPU
selection and the confidence interval from the archived reports.
The archive contains the source patch, three new source files,
build/test commands and receipts, and the runner's measurement
dependencies and frozen fixture manifest. Reproduction uses the original
fixture and reference paths from the manifest.
