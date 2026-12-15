# Zstd canonical Complete11 preparation, 2026-12-15

Filling Complete11 during canonical tree construction reaches
**1.001206x** current Vort on the four frozen targets, with conditional
paired-log CI95 **[0.998446, 1.002955]**. Controls reach **0.997364x**.
SAO cold/prepared are **0.996112x / 1.004843x**, missing the declared
1.20x repaired-row gate. The candidate stays outside production.

| Frozen scenario | Candidate / current | Qualified CPU |
| --- | ---: | ---: |
| dickens-1m-prepared | 1.001709x | 11 |
| mozilla-full-prepared | 1.002180x | 11 |
| nci-64k-cold | 0.998614x | 2 |
| sao-full-cold | 0.996112x | 11 |
| sao-full-prepared | 1.004843x | 11 |
| x-ray-64k-prepared | 0.995666x | 11 |
| xml-64k-cold | 0.997815x | 11 |

The private canonical builder is now a cohesive module and preserves the
original weight/count mutation and tree acceptance. It fills adjacent,
bounded Complete11 ranges alongside prefix assignment, publishing complete
only when all 2,048 slots are initialized. A call-owned 4 KiB table is borrowed
through the synchronous block decode chain. Cache policy and capacities stay
unchanged; no frame-sized table collection is introduced.

The parser reads Sequence_Count once before construction, stores its result
and defers the error until after tree/stream validation. This preserves the
original error ordering and previous-tree publication. Metadata excludes
paths that attempt normal/wide/sparse X2; X2 decline retains the original
fallback. Direct-weight and treeless paths keep their existing construction.
An accepted but incomplete canonical tree cancels preparation and follows
the original fallback.

Exact instruction breakpoints establish the intended route on original
wires. Current SAO makes **306** large-decoder and **306** standalone
Complete11-builder calls per decode, in cold and prepared lifecycles.
The candidate still makes **306** large-decoder calls and **zero** standalone
builder calls. NCI and XML cold change from one standalone builder call to
zero, with one large-decoder call retained. These observations remove the
second canonical-node traversal; table filling remains necessary.

The initial candidate embedded separate prepared/fallback decoding loops,
producing a 4,693-byte large decoder. Sharing one loop reduces it to
**2,718 bytes**, versus **2,670** current. The tree constructor grows from
**6,682 to 7,236 bytes**. Code size and removed calls are implementation
facts; the matched whole-operation timing determines rejection.

Native ReleaseSafe canonical and route contracts passed **14/14 tests,
5/5 steps** after the shared-loop change. Existing direct/FSE/generated/
malformed tree comparisons against Zig std passed **15/15**. Tests cover
all complete entries, widths1/7/8/11, sparse/zero/256-symbol trees,
256 generated valid trees,512 malformed weights, reuse and guards;
16 KiB and non-quarter four-stream output, every shortened/empty/zero-marker
stream, exact backing on errors, absent/incomplete lookup, treeless/raw/RLE
reuse, and tree/layout/count error precedence.

An initial route test expected TruncatedFrame for a shortened stream that
kept its marker. The unprepared reference returned CorruptFrame through the
established tail cursor. The corrected test requires that same error from
both paths and compares all bytes already written. Failed and successful
terminal receipts are preserved. ReleaseFast probe build passed11/11;
the final executable passed all **144 original wire/lifecycle byte, input
preservation and destination-guard cases**. No full-library/cross-platform
candidate gate followed the performance rejection.

The screen retains **8 windows /384 children**, seven qualified rows and
one NCI CPU11 rejection. Each window uses eight outer AB/BA pairs, three
fresh children per side and two warmup/six measured inner pairs. The first
CPU with sibling activity<=1% from11,2,13,4,6 qualifies. The original
compiler tree was suspended during timing and restored at exit.
The 3%/CI/SAO20%/0.98-floor/full144 acceptance gates remain unchanged.
Point estimates use selected child medians; intervals use paired-log samples
conditional on observed windows and selected children, without corpus/ASLR
selection uncertainty.

Original compressed files, caller-output cold/prepared lifecycle,
Zig0.16.0 LLVM ReleaseFast, x86_64-linux-gnu skylake+pku+sgx and one codec
thread match the [default-ASM baseline](../zstd-default-asm-baseline-20261215/README.md).
The host is an i7-10700K. Competitor: libzstd1.6.0 default ASM, upstream
01b7154f1172432f8abe9b3bb9909e14a1176b7d; SHA256
8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b.
The temporary table adds call-stack storage; stack high-water, full-library
resource contracts, peak heap/RSS and a full-corpus performance claim are
outside this rejected screen.

```sh
cd docs/performance/decode/zstd-canonical-complete11-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay verifies source/binary identities, exact construction counts, every
final correctness receipt and all original A/B reports. The next independent
candidate uses a 256-entry modern OF table while keeping LL/ML at512,
reducing unused state/spec/cache storage without changing wire symbols.
