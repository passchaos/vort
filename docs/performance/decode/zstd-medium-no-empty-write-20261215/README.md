# Zstd packed Medium empty-literal write screen, 2026-12-15

Skipping the temporary literal store for zero literals reaches
**0.893761x** the original packed Medium throughput on the two NCI targets,
with conditional paired-log CI95 **[0.892986, 0.896646]**.
The candidate reaches **1.060990x** current Vort; the original packed
executable reaches **1.187107x** current Vort in the same windows.
Both miss the required 20% gain on each repaired target and remain
outside production.

| Scenario | Skip empty / current | Packed / current | Skip empty / packed |
| --- | ---: | ---: | ---: |
| nci 65536 19 cold | 1.044360x | 1.182136x | 0.883451x |
| nci 65536 19 prepared | 1.077885x | 1.192099x | 0.904191x |
| sao full 3 cold | 0.994724x | 1.005845x | 0.988943x |
| sao full 3 prepared | 1.002836x | 1.001013x | 1.001821x |
| dickens 1048576 3 prepared | 1.004937x | 1.002253x | 1.002678x |
| mozilla full 3 prepared | 0.995059x | 0.999041x | 0.996014x |
| x-ray 65536 3 prepared | 1.004617x | 1.000312x | 1.004304x |
| xml 65536 19 cold | 0.994586x | 0.998246x | 0.996334x |

The exact-store debugger observed **1,326** short literal stores per NCI
decode in the original packed executable, including **499** zero-literal
stores. The candidate executes **827** short stores and **zero** zero-literal
stores. Cold was observed over two decodes; prepared over three. Both
executables made zero short literal stores on the XML control. These are
actual instruction counts from separate debugger runs. Removing the stores
changes branches and generated code; the end-to-end result rejects the change.

The change only skips literal copy inside the admitted wide match path,
where offset >=16 and the first 16-byte match write overwrites the temporary
literal store. Cold fallback keeps the original complete-buffer/error
behavior. The packed source patch is preserved with its exact preimage;
the candidate starts at `d0ac1c21a575cd4cfa7f393df4557e37b03db72d`.
The source comparison confirms current Zstd and decode probe inputs still
equal epoch `8e9f46beab8d882ebae7aa49990653bcabe65f70`.

## Correctness and sampling

ReleaseSafe Medium contracts passed **15/15 tests, 5/5 steps**;
ReleaseFast probe build passed **11/11 steps**. All **144** original
wire/lifecycle checks passed exact decoded bytes, input preservation and
destination guards. The contracts include zero-literal match lengths
16, 17 and 33 with a successful first match followed by OutputTooSmall,
checking the entire destination backing and decoder/frame states.
These are candidate-specific checks; no full-library or cross-platform
candidate gate was run after the performance rejection.

The eight qualified scenarios retain **9 windows / 486 child reports**,
including one rejected NCI cold window with sibling activity above 1%.
Each window uses all six permutations of current, packed and skip-empty,
three fresh children per role/order, two warmup and six measured pairs.
The first eligible CPU from `11,2,13,4,6` qualifies. This screen ran without
active compilers; the wrapper resumed the two diagnostic build trees on exit.

Point estimates use selected child medians; confidence intervals use the
paired-log statistic over measured samples. They condition on the observed
windows and selected children and do not estimate corpus/ASLR uncertainty.
A point estimate may lie outside an interval for that different statistic.
All six controls stay above 0.98x current Vort. The target criterion remains
at least 1.20x each, target geometric mean >=1.03x with CI excluding parity,
then the complete 144-row performance and portability gates.

For the same NCI windows, current/packed/skip-empty throughput relative to
co-timed default-ASM libzstd is **0.635735/0.752129/0.665435x** cold and
**0.747025/0.886352/0.803121x** prepared. These eight-scenario diagnostics
show remaining gaps and cannot establish industry leadership.

The probes use Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu
`skylake+pku+sgx`, one codec thread, caller-owned output and an i7-10700K
host. The original 72 wires and pinned default-ASM libzstd 1.6.0 match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
Reference upstream: `01b7154f1172432f8abe9b3bb9909e14a1176b7d`;
reference SHA256: `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.
Peak memory, RSS and a full-corpus performance claim are outside this screen.

```sh
cd docs/performance/decode/zstd-medium-no-empty-write-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay checks source/probe identities, both exact-store observations,
144 correctness receipts and every original triple before rebuilding all
three contrasts. Raw sources, patches, commands, stdout hashes, rejected
windows and terminal receipts are preserved without caches or executables.
The next isolated candidate localizes repeat offsets in the original packed
kernel and must preserve mutations made before resolver/copy errors.
