# Zstd 13-bit X2 decode into private literal staging, 2026-12-15

The six X-ray L3 targets reach **0.962587x** the current Vort throughput
geomean, with conditional CI95 **[0.961288, 0.964528]**. The control
geomean is 0.992110x, and XML falls below the 0.98x floor. The experiment
stops at the screen. The [144-row reference baseline](../zstd-default-asm-baseline-20261215/README.md)
continues to measure Vort at 0.828242x default-ASM libzstd 1.6.0.

| Scenario | Candidate / original Vort |
| --- | ---: |
| X-ray 64 KiB L3 cold | 0.942005x |
| X-ray 64 KiB L3 prepared | 0.938560x |
| X-ray 1 MiB L3 cold | 0.960615x |
| X-ray 1 MiB L3 prepared | 0.955370x |
| X-ray full L3 cold | 0.990984x |
| X-ray full L3 prepared | 0.989322x |
| X-ray 64 KiB L19 prepared | 0.997492x |
| X-ray full L19 prepared | 1.000303x |
| SAO full L3 cold | 0.994596x |
| XML 64 KiB L19 cold | 0.976228x |

The candidate extends the existing X2 kernel to a 13-bit, 32 KiB table
and batches four lookups before each refill. It computes second-level
rank offsets from one rank row and borrows the parsed tree. The
successful staged path avoids copying the tree or the enclosing section.
Four existing sequence executors may try it with a private literal
destination and 16 KiB or more of regenerated literals at 66–87.5%
compressed ratio, excluding exactly 66%. A non-success status re-enters
the existing decoder for error and progress behavior. The candidate
also changes the shared X2 rank builder, so the timing does not isolate
the cost of switching lookup width alone.

The two ReleaseSafe module tests cover mixed one- and two-symbol
entries, independent stream tails, destination guards and bad markers.
The ReleaseFast probe passes original-wire checks for all 12 X-ray
size/level/lifecycle combinations. A separate breakpoint on the
actual 13-bit ABI return records 3/3 successful calls on the prepared
64 KiB L3 probe, including priming, and zero calls on the L19 control.
These breakpoint runs are outside the timing samples.

The [code-length census](code-lengths.json) reconstructs the exact
original X1 stream lengths from each canonical tree and compressed
stream. On X-ray 64 KiB L3, 57,077 literals allow 1,963 ideal greedy
pairs at width 11, 16,664 at width 13 and 24,325 at width 14. Width 13
could save 29.2% of lookups before accounting for the batch and tail
rules. On full SAO L3, 2,430,742 of 4,464,797 observed literals use
eight-bit codes, and a 13-bit table can pair at most 419,132 adjacent
codes in the counted greedy pass. All 306 SAO sections fall outside
this candidate's selection. The census records code lengths and
pair opportunities, without measuring lookup latency or attributing
the timing regression to any individual cost.

The candidate binary SHA256 is
`ca1470db4433583fa103f26c3046113f225acd4d1494c9820416a8b7ec52d129`.
The comparison uses the original f49 Vort probe and default-ASM
libzstd 1.6.0, SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`,
with the original compressed bytes and the corresponding cold and
retained-context APIs. Vort uses Zig 0.16.0 LLVM ReleaseFast,
`x86_64-linux-gnu` and `skylake+pku+sgx`, with one codec thread on the
i7-10700K development host. The manifest retains input and compressed
sizes and hashes. Every batch checks decoded bytes, input preservation
and destination guards. The screen makes no codec memory or RSS claim.

The 10 rows retain 12 windows and 576 child reports. Two windows fail
the 1% SMT activity limit; selection takes the first qualified CPU.
Each window uses eight balanced outer pairs, three fresh children
per side, and two warmup plus six measured inner pairs. The measured
batch sizes are 100, 20 and 1 for 64 KiB, 1 MiB and full files.
The interval is conditional on the fixed rows and selected children.
The in-progress diagnostic root build was suspended for the sampling
window and resumed immediately afterward. The first isolation attempt
exited before sampling because it missed a worker-thread child. The
archive retains the initial rejection, the final suspended process
states and the resume receipt.

```sh
cd docs/performance/decode/zstd-staged-x2-13-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

The replay recomputes results from all timing reports without running
a codec. The archive also retains the candidate source patch, source
and binary hashes, compilation and correctness receipts, normalized
tree captures, and the frozen input manifest and commands.
