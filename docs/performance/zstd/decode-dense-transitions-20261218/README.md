# Zstd Dense sequence transitions after copies, 2026-12-18

Status: **performance/native/full root/WASI checks passed**.
This is an incremental decoder change, not an industry-best claim. On the
current-source matched 144-row matrix the candidate improves **1.03759x**
geomean over its baseline, with conditional 95% CI **[1.03266x, 1.04308x]**
and no row below 0.98x. Candidate/libzstd 1.6.0 geomean is **1.01135x**;
68 of 144 conditions still run slower than the reference.

Base: `8120706` (production code from `c1f6404`). Candidate:
`03ac1c514b063d62d444cb4e65739cf88fa9cf19`,
`perf(zstd): defer dense FSE transitions until after sequence copies`.
The full frozen-source root test has completed successfully; production
identities are unchanged by the subsequent documentation commits.

## Implementation and contracts

The Dense all-FSE executor keeps the three transitions in one joined word
through literal and match copies, then extracts the deltas and adds the three
next-state bases. The rare ungrouped reader packs its independently decoded
deltas into the same word. This shortens the lifetime of three resolved FSE
states through the copy branches. Literal/offset resolution order, grouped
bit consumption, checked tails, last-sequence behavior, frame retention, and
partial-output/error publication remain unchanged.

Prepared Dense sequence execution now belongs to the 193-line
`src/zstd/sequence/dense_executor.zig`; Huffman preparation, dispatch and a
small private adapter remain in the root. `transition_group.split` shares the
saved-word extraction with the ordinary grouped reader. Its existing oracle
now also checks delayed extraction and exact repacking at every state width
and group alignment. No public API, heap allocation, thread creation or
literal scratch capacity is added.

## Matched matrix

The 144 conditions cover 12 Silesia files, 64 KiB/1 MiB/full sizes, L3/L19
frozen upstream wires, and cold/prepared public caller-buffer APIs. The
reference is the pinned default-ASM libzstd 1.6.0. Both roles use Zig 0.16.0
ReleaseFast, x86_64-linux-gnu, `skylake+pku+sgx`, one codec thread, and aligned
input/output buffers with 64-byte guards. Hardware is an Intel Core i7-10700K
at 3.80 GHz. This is a development-host observation with unrelated host work
and a separately pinned root test process, not a dedicated-host ranking.

Each condition retains eight qualified child reports in `BCCBCBBC` order,
four baseline and four candidate. Each child records two warmup pairs and six
measured pairs, with 100/12/1 decodes per side for 64 KiB/1 MiB/full. Every
iteration checks output count; every batch checks full output, input identity
and guards. A child must have CPU-time/wall-time >=0.95, maximum/minimum paired
duration <=1.20 on both implementations, and sibling busy <=1%. Core order is
3, 13, 0; the first complete qualified window is retained. No speed-based
child selection occurs. The final condition distribution is 120 on CPU3,
23 on CPU13, and one on CPU0.

The initial run stopped after two conditions when the next condition could
not obtain a qualified window under unrelated compilation load. After a
verified host-state change the same plan resumed without repeating completed
conditions. The original partial windows, rejected children, command/exit
receipts and eight raw sibling ticks remain in the archive.

The row statistic is the ratio of median child `reference_ns/vort_ns` values
for candidate and baseline. The 4,000-draw bootstrap (seed 20261218) resamples
children within the fixed corpus and qualified windows; it does not cover
host or corpus-selection uncertainty.

| Metric | Value |
| --- | ---: |
| Candidate / baseline geomean | **1.03759x** |
| Conditional CI95 | **[1.03266x, 1.04308x]** |
| Worst row | 0.98998x, x-ray 1 MiB L3 prepared |
| Rows below 0.98x | **0** |
| Baseline / libzstd geomean | 0.97471x |
| Candidate / libzstd geomean | 1.01135x |
| Rows at or above libzstd | 76/144 |

| Prepared condition | Candidate / baseline | Candidate / libzstd | Instructions C/B |
| --- | ---: | ---: | ---: |
| Mozilla 1 MiB L3 | 1.03044x | 0.85827x | 0.94463 |
| Mozilla 1 MiB L19 | 1.01295x | 0.85485x | 0.96756 |
| x-ray 1 MiB L19 | 1.02389x | 0.96702x | 0.97606 |
| x-ray full L19 | 1.00603x | 0.95896x | 0.99326 |
| Dickens 1 MiB L3 | 1.08199x | 1.07284x | 0.91618 |
| Samba full L19 | 1.05804x | 0.93384x | 0.93402 |
| SAO full L3 | 1.01267x | 0.94277x | 0.97492 |
| NCI 64 KiB L19 | 1.00832x | 1.09256x | 1.00000 |
| XML full L19 | 1.03784x | 0.92765x | 0.93387 |

## Instruction and generated-code evidence

A separate 144-condition PMU diagnostic uses the existing opening-thread
userspace group around the Vort decode batch. Timers, reference decode and
full validation lie outside the counters; loop/count/mix bookkeeping remains
inside. Raw enabled/running times must match, and values are not scaled.
Four children per condition, two per role, retain all six measured pairs.
Timing from this diagnostic is ineligible for throughput acceptance.

Candidate/baseline instruction geomean is **0.94230** (5.77% fewer).
No instruction row increases beyond 1/0.98. These are whole public decode
batches, not isolated transition microbenchmarks.

The two sized native Dense instances decrease from 1,682/2,245 to
1,503/2,071 bytes, and from 381/504 to 352/467 static instructions.
Stack references decrease from 139/174 to 111/152. The corresponding initial
stack reservations decrease by 64/16 bytes; this is static code evidence,
not a measured codec stack high-water or RSS result. Codec heap/RSS was not
measured in this performance slice.

## Rejected follow-ups

| Candidate | Retained result | Decision |
| --- | --- | --- |
| Dense 16-bit adjacent bit metadata | Six-row diagnostic throughput GM 0.99501x; target instructions only 0.2%-0.4% lower | Reverted |
| Dense scalar recent offsets | Six-row diagnostic GM 0.87606x; Mozilla instructions +20.8%/+29.5%, Dickens +45.3% | Reverted |
| Dense explicit vector recent offsets | Two-row diagnostic GM 0.99642x, instructions neutral | Reverted |
| Raw transitions after copies | Five-row instruction C/B GM 1.01419; Mozilla L19 +3.15%, x-ray L19 +3.08% | Reverted |
| Raw packed deferred next-state bases | Five-row instruction C/B GM 1.01047 | Reverted |
| Raw short literal copy using bounded block padding | Six-row instruction C/B GM 0.99791; guarded eight-row throughput GM 1.01827x, below the 3% default bar | Reverted |
| Raw direct-offset store with an identity-ASM width hint | Five-row instruction C/B GM 1.00113 | Reverted |
| Wide transitions after copies | Eight-row instruction C/B GM 0.99790; guarded eight-row throughput GM 1.00135x | Reverted; larger-route acquisition is partial |
| Raw borrowed typed FSE entries | Six-row instruction C/B GM 0.99283; guarded eight-row throughput GM 1.00248x | Reverted |
| Raw branchless OF extra extraction | Six-row instruction C/B GM 1.00149 | Reverted |
| Raw grouped zero ML/LL extra pair | Six-row instruction C/B GM 1.00092 | Reverted |

The later five candidates use `03ac1c5` as their source base and compare with
the frozen Dense binary. The complete eight-row Wide and borrowed-Raw
screens use the same CPU/wall, pair-spread and sibling guards as the primary
matrix, with core order 3, 13. Their conditional CI95 values are respectively
**[0.99816x, 1.05316x]** and **[0.99952x, 1.01070x]**; minimum rows are
0.99551x and 0.99391x. Neither reaches the default 3% end-to-end bar.
PMU diagnostic timing is ineligible. The Wide full-output/state/64-mutation
oracle and the borrowed-Raw/zero-pair exact Raw oracle each pass 13/13 native
tests. An initial borrowed-Raw filter matched no root test and only ran the
12 imported tests; that log is retained separately and supplies no Raw-oracle
claim. All candidate code is reverted in the experimental worktree.

A subsequent 72-wire scan validates public full output and guards before
inspecting the prepared tables. It counts 1,395,487 raw all-FSE sequences:
81.40% have direct OF extra widths, 96.94% have zero LL extra width,
98.44% have zero ML extra width, and 94.21% have matches at most 16 bytes.
There are 786 four-stream all-FSE blocks with more than 16 KiB regenerated
literals, totaling 82,233,541 decoded bytes. Their largest Wide contributions
come from full Mozilla L3, OSDB L3/L19, x-ray L3/L19 and OOffice L3.

Those route counts motivated a separate planned 14-row Wide acquisition,
without selecting by measured speed. Its first two qualified windows are
Mozilla full L3 prepared **1.00159x** and OSDB full L3 prepared **1.02641x**.
The next condition cannot obtain a full qualified window on cores 3 or 13.
After the census lane becomes available, a new plan measures only the twelve
uncompleted conditions on CPU0. It retains OSDB full L19 prepared
**1.05726x** and x-ray full L3 prepared **1.01147x**, then fails qualification
at x-ray full L19. No completed condition is repeated. SMT activity and
paired-duration spread cause the qualification failures; child decodes exit
0 and retain their output/input/guard validation. **Only four of fourteen
planned conditions have qualified windows.** No aggregate acceptance,
control pass or Wide adoption is inferred from this partial acquisition.
The four accepted windows and all rejected children remain available for
replay rather than relaxing the qualification thresholds.

The 72-wire descriptor census validates full public output/guards before
inspecting prepared blocks. Across 7,419 sequence blocks it finds 6,523 fresh
descriptions and 98 consecutive equal descriptions. Their saved FSE-table
bytes total **zero**, so all consecutive hits involve modes with no fresh FSE
table to rebuild. No all-FSE block has an offset table whose every entry
requires more than one extra bit. These two proposed specializations are
therefore not implemented. The existing small-frame warmed cache is outside
this proposed per-frame-consecutive cache scope.

## Verification and replay

Native Dense full-byte/state/64-mutation oracle, 32-bit x86 oracle and delayed
transition-width oracle pass. Eight additional focused filters pass, covering
Dense routing, Generic bulk, output limits, in-place decode, treeless reuse,
mixed repeat tables, raw all-FSE and total-memory budgets. Complete native/WASI
checks (`taskset -c 0,7,8 zig build -j3 check check-wasm --summary all`) exited
0 with **569/569 steps succeeded; 254/254 tests passed**. Their full log is
`raw/check-wasm.log.xz`. The full frozen-source root test exits 0 with **15/15 steps succeeded;
6298/6300 tests passed (2 skipped)**. Its complete log and exit receipt are
`raw/root-test.log.xz` and `raw/root-test.exit`. The completed root test plus
the earlier native/WASI checks cover the required `test check check-wasm`
gate. Integration receipts identify the final main-branch state separately.

An isolated test overlay also passes 13/13 tests on native and 32-bit x86.
Its named kernel contract compares a successful 70-bit ungrouped sequence
with the scalar reader and byte-copy oracle, then checks truncation, short
output and insufficient regenerated literals. It verifies unchanged input,
spec/frame state and unpublished decoder state on failure. The production
kernel matches the frozen candidate byte-for-byte; only the overlay contains
the private test aliases and capability fixture. Overlay source, kernel hash
and initial/final logs are retained under `raw/supplement/`.

`verify.py` independently validates every selected report's exact APIs,
fixture/binary identity, role order, sibling ticks, qualification and PMU
payloads, then reconstructs the row statistics and seeded CI. Six deliberate
mutations are rejected. The first replay assumed measured pair IDs started
at zero; raw records start after the two warmup IDs. That replay-script check
was corrected without changing samples or native code, and its failed log
is retained separately.

```sh
python3 verify.py --negative-tests
```

`raw/followups.tar.xz` and its SHA256 manifest preserve the five later
candidates' patches, the independent Wide module, complete/partial plans,
every child report and qualification receipt, failed initial build, native
oracle logs, route probe/source/command and both sampling drivers. Binary and
patch identities are in `raw/followup-identities.json`. `verify_followups.py`
reuses the primary exact API/fixture/PMU/SMT checks, reconstructs both complete
eight-row screens and their seeded CIs, verifies each retained partial window
independently, and checks the 72-wire census totals. It does not synthesize
results for missing conditions. Its successful result is saved as
`raw/followups-replay.json`.

```sh
python3 verify_followups.py
```

`raw/measurements.tar.xz` contains all selected, rejected and initial partial
windows plus instruction reports. `raw/measurements-manifest.json` preserves
their sizes, SHA256 and original nanosecond mtimes. Other raw files bind the
source patch, source/dependency/fixture identities, binary hashes, complete
statistics, generated-code listings, focused logs and follow-up diagnostics.
