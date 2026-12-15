# Zstd modern OF256 table capacity, 2026-12-15

Reducing modern offset FSE storage to its 256-state format limit reaches
**1.000127x** current Vort on four frozen targets, with conditional paired-log
CI95 **[0.998516,1.003109]**. Controls reach **1.005423x**. SAO cold/prepared
are **0.997870x/1.000705x**, below the declared20% repair gate.
The candidate stays outside production despite its smaller workspace.

| Frozen scenario | Candidate / current | Qualified CPU |
| --- | ---: | ---: |
| dickens-1m-prepared | 1.001760x | 11 |
| mozilla-full-prepared | 1.000178x | 11 |
| nci-64k-cold | 1.003809x | 2 |
| sao-full-cold | 0.997870x | 13 |
| sao-full-prepared | 1.000705x | 11 |
| x-ray-64k-prepared | 1.003764x | 11 |
| xml-64k-cold | 1.008702x | 11 |

The modern OF accuracy limit is8, so its physical table now has256 entries;
LL/ML retain512 and every SequenceSymbol remains8 bytes. A cohesive table
module preserves metadata/accessors. Runtime Source selection returns a
read-only entries view; resolved table construction, dictionary parsing and
necessary encoder bridges preserve their field values and read/error order.
Legacy's independent tables retain their original log10 support.
Cache policy, active-mode copy/reset and the64KiB workspace bound remain.

Native ReleaseSafe executed the following exact old/new layout assertions:

| Object | Current bytes | OF256 bytes | Saved bytes |
| --- | ---: | ---: | ---: |
| table | 4112 | 2064 | 2048 |
| spec | 12384 | 10336 | 2048 |
| tables | 12376 | 10328 | 2048 |
| frame | 13440 | 11392 | 2048 |
| cache | 50672 | 42480 | 8192 |
| workspace | 56344 | 48152 | 8192 |

The workspace request is **56,344 ->48,152 bytes**, saving8KiB (14.54%).
Parent dispatch assembly contains original OF copy immediates0x1010 and
compact0x810, plus state publication0x3054 ->0x2854. The report binds those
instructions to exact current/candidate binaries and replay rebuilds their
census from raw assembly. These are static emitted copy sizes, not dynamic
copy counts or causal throughput attribution.

Native OF256 contracts passed **15/15 tests**, including old512 checked
state255/256 behavior, all accessors/views, logs5–8 singleton/balanced/low/
sparse normalized distributions and an optimized/scalar builder comparison.
Existing FSE tests passed **64/64**, Source sequence tests **14/14**, prepared
dictionary reuse **13/13**, and decode memory quotas/publication **44/44**.
Each build ended with5/5 steps. ReleaseFast public probe passed11/11 steps;
all **144 original wire/lifecycle cases** passed decoded bytes, input
preservation and destination guards.

The first OF256 contract compile failed because a test compared many-item
and single-item pointer types. The corrected comparison uses the array slice
pointer; both the failure and successful receipts remain preserved.
The production bridges and normalized state bounds required no relaxation.
No candidate full-library/WASM or full performance matrix gate followed the
performance rejection; the resource result is scoped to verified native
layouts and the complete native decode-memory gate.

The fixed seven-row screen retained **10 windows/480 child reports**,
seven qualified rows and three SMT rejects. Each window uses eight outer
AB/BA pairs, three fresh children per side, two warmup and six measured
inner pairs. The first CPU with sibling activity<=1% from11,2,13,4,6 qualifies.
The owned diagnostic compiler tree was suspended during timing and resumed
at terminal exit. The3%/CI/SAO20%/0.98-floor/full144 gates are unchanged.
Point estimates use selected child medians; intervals use paired-log samples
conditional on observed windows/children and omit corpus/ASLR uncertainty.

Original compressed bytes, caller-output cold/prepared lifecycle,
Zig0.16.0 LLVM ReleaseFast, x86_64-linux-gnu skylake+pku+sgx and one codec
thread match the [default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md).
Host:i7-10700K; competitor:libzstd1.6.0 default ASM, upstream
01b7154f1172432f8abe9b3bb9909e14a1176b7d, SHA256
8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b.
Co-timed reference ratios are independently derived in matched-reference.json.
RSS and whole-codec stack high-water were outside this screen.

```sh
cd docs/performance/decode/zstd-of256-tables-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

The next independent pilot separates up to eight raw entropy records from
sequential offset resolution/match copying in the original packed Medium
kernel. It preserves earlier copy-error precedence over queued later entropy
errors and retains the original path for input/output overlap.
