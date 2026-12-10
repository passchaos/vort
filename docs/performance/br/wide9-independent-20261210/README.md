# Context-independent wide9 literal decoding

Production and regression gates are saved in commit `d7826de`. Its four changed
source/build files match the measured integrated overlay byte for byte.

The wide9 executor previously calculated a literal context, indexed the
context map, and updated two previous bytes for every decoded literal even
when all contexts in the block selected the same tree. The new path checks
all literal block types once per meta-block and selects a specialized loop.
Each literal run fixes its tree and root lookup after any block switch.
Command, distance, dictionary, copy and error/progress rules are unchanged.

The upstream invariant is visible in Brotli 1.2.0 revision
`558fc647cdaf391228d614ca85f711e02e4e583b`, `c/dec/decode.c`:
`DetectTrivialLiteralBlockTypes`, `PrepareLiteralDecoding`, and the
`trivial_literal_context` branch in the command loop. Vort uses its own
prepared wide9 tables and conservatively specializes only meta-blocks whose
complete literal maps are independent. Different literal block types may
still select different trees. Packed fallback pointers are resolved at the
point of use rather than retained across cache replacement.

## Scope and acceptance

The frozen semantic coverage identifies three targets: x-ray 64 KiB q6,
sao/full q6, and mozilla/full q6. They contain seven independent wide9 blocks
and 5,277,701 literal symbols in the 72-row Brotli matrix. Mozilla's other
wide10 blocks are outside this change. No lookup table, heap allocation or
public option is added.

The complete declared campaign contains all 72 Brotli cold rows and six
cross-codec lifecycle controls: Deflate mr 64 KiB L6, Zstd mozilla 1 MiB L3,
and Zstd nci 64 KiB L19, each cold and prepared. Deflate prepared retains
only the reference decompressor. The acceptance thresholds are target
geometric mean >=1.03x with its interval excluding parity, x-ray >=1.20x,
every non-target row >=0.98x, and a positive whole-Brotli fixed-row interval.
The eligible complete matrix below is kept separate from the initial screen
and from both quarantined later epochs.

All probes use ReleaseFast / `skylake+pku+sgx`, Zig 0.16, one thread on CPU 15
of an i7-10700K, governor powersave. References are pinned libdeflate 1.26,
libzstd 1.6.0 and libbrotli 1.2.0; the Brotli transitive common-library path
is pinned as well. Frozen fixtures cover all twelve Silesia files at
64 KiB/1 MiB/full and two settings per codec. This is development-host
evidence and does not certify industry leadership.

## Eligible complete matrix

The corrected isolated epoch completes **78 rows / 312 outer pairs / 1,872
raw child reports** with all 157 build-tree isolation checkpoints passing.
Each row has AB, BA, AB, BA outer order; each side runs three fresh children
and selects the one with the least combined Vort+reference measured time.
All children remain archived. Intervals below use 5,000 fixed-row pooled
paired-log bootstrap resamples of the four outer pairs per row. They do not
cover other hosts, corpus selection or child-selection uncertainty.

| Scope | Throughput vs baseline | Paired 95% interval |
| --- | ---: | ---: |
| x-ray 64 KiB q6 | 1.203780x | [1.197268, 1.210137] |
| sao/full q6 | 1.289071x | [1.281475, 1.296174] |
| mozilla/full q6 | 1.017433x | [1.013085, 1.023611] |
| Three declared targets | 1.164421x | [1.160630, 1.168044] |
| All 72 Brotli rows | 1.006608x | [1.005739, 1.007496] |
| All 75 non-target controls | 1.000296x | [0.999438, 1.001137] |
| Six cross-codec controls | 1.000773x | [0.997794, 1.003488] |

Every predeclared experiment gate passes. The minimum control point estimate is 0.991771x,
above the 0.98 floor. The x-ray point estimate exceeds 1.20x; its interval
lower bound is below 1.20, so this is not a confidence guarantee of at least
20% improvement. The result meets the declared target bar while improving
whole-Brotli throughput by only **0.66%**; it does not close the overall gap.

The same eligible selected reports place candidate cold Brotli throughput at
**84.16% of libbrotli 1.2.0**, or 1.18816x its time (402.22 versus 477.90 MiB/s
geometric means). These reference-position points average all six internal
paired log ratios over four selected children for each of 72 equal-weight
rows. They differ from the outer-pair median-based before/after statistic
above; no new ranking interval is claimed. Exact derivation and scope are in
`current-brotli-reference.json` inside the archive.

The weakest candidate rows under that same estimator are samba/full q6
(64.92% of reference throughput), samba/full q11 (66.59%), and nci 64 KiB
q11 (67.04%). The scope survey distinguishes their costs: all three samba
q11 meta-blocks use **context-dependent** wide9 (1,918,700 literals); samba
q6 instead uses one independent external-generic and two dependent wide10
blocks. The nci row uses an external postfix path with just 2,296 literals.
Profile the dependent paths separately rather than assuming another wide9
independent specialization can close these gaps.

## Initial screen and mechanism

The isolated prototype's initial verified screen has four AB/BA pairs per
row, six internal Vort/reference rounds and two warmups. Nine whole-operation
rows give 1.05437x [1.04897, 1.05983]; the three targets give 1.15906x and
the minimum control is 0.99322x. Target rows are:

| Row | Candidate / baseline throughput | Paired 95% interval |
| --- | ---: | ---: |
| x-ray 64 KiB q6 | 1.27742x | [1.26396, 1.29089] |
| sao/full q6 | 1.18900x | [1.17834, 1.20033] |
| mozilla/full q6 | 1.02536x | [1.01476, 1.03608] |

Separate Vort-only PMU batches show instructions per call falling 13.91%
for x-ray and 18.69% for sao; cycles also fall. These counters cover the
public Vort decode batch and its loop bookkeeping, not the reference or
full-output validation. PMU wall times include counter-control overhead
and are not throughput acceptance samples. All hardware groups ran without
multiplexing or scaling. Raw branch and branch-miss groups are retained.

The `.text` section size stays 1,054,105 bytes, but its start address moves
256 bytes; equal size does not imply equal layout. Custom executable sections
grow by 16,549 bytes (320 bytes in the old section and a new 16,229-byte
section). Data/BSS sizes stay unchanged. Original dependent payload symbol
sizes and static stack reservations remain unchanged; the new independent
wrappers reserve 344..472 bytes in their prologues. This is not a measured
maximum call-chain stack. All executable section bytes and addresses match
between the isolated prototype and final integrated probe, while their
debug/source identities differ.

## Recorded adoption decision and remaining product gates

This is a bounded decoder-kernel increment, not the architecture's Brotli
convergence/product milestone: candidate time is still 1.18816x the reference,
above the 1.10x convergence target. This records a one-increment exception to section 10.4 for `d7826de`:
accept the frozen, isolated development-host matrix as engineering merge
evidence for this wide9 CI increment. The dedicated-host merge-verification
requirement itself remains outstanding. The three predeclared target rows are
the primary scope; all 72 Brotli rows constrain whole-operation benefit and
non-regression. This exception grants no product qualification, does not relax
the next increment's bar, and still requires a dedicated-host repeat before
claiming that qualification. It is based on the new reproducible targeted and
complete-corpus evidence, not on a historical report or schedule pressure.

There is an explicit text-budget exception. The union of `br.*` function ranges
and complete `.vort_br_*` executable sections grows **192,081 to 208,630 bytes
(+8.62%)**, while all executable sections grow 1.34%. The exclusive measure
includes dedicated-section padding and excludes shared Huffman/match-copy/std
code. It must not be hidden by quoting only the unchanged ordinary `.text`
size. `codec-text.json` retains the exact metric and ranges.

Accept this 16,549-byte generated-code cost for the otherwise absent independent
wide9 path: public whole-operation targets improve 16.44%, the known x-ray cliff
improves 20.38%, sao improves 28.91%, the complete Brotli interval is positive,
and every control point remains above 0.99x. The existing path cannot remove
context dependence from those uniform maps; the separate specialization removes
that work while retaining its dependent executor and avoiding larger pair tables
or any new heap allocation. This is the recorded narrow decision under the
architecture's text exception, not a general relaxation of its 5% threshold.
Future growth needs new evidence; literal-only sharing/extraction remains a
follow-up to reduce duplicate generated command/distance code without losing
this measured benefit. Static frame reservations do not establish the broader
architecture's worst-case stack product target.

## Rejected timing epochs and corrected isolation

The first 78-row matrix (`full-matrix`) and its fixed 20-pair control follow-up
(`control-confirmation`) are **timing-ineligible in their entirety**. The
initial pause implementation walked `/proc/PID/task/PID/children`, which lists
only the children of that one thread. It missed a compiler started by a build
worker thread. Pausing the parent does not pause its children. Those raw samples,
point estimates, confidence intervals and even the follow-up's original
`acceptance=true` remain preserved under `timing-quarantine.json`; none can
justify adoption and none is pooled into the corrected epoch.

The corrected `full-matrix-isolated` epoch uses the same frozen executables,
fixtures, references and sampling counts. `isolation.py` discovers the complete
build subtree through PPID closure over all process entries. It records each
PID's start time, cumulative user+system CPU ticks and thread IDs, stops each
process and asserts every thread's stopped state. A real worker-thread child
regression reproduces the old omission and verifies the new discovery.

The runner checks before and after every row and at completion (157 records),
rejecting changed identities, thread sets, descendant sets or increased CPU
time. It also checks for other active Zig processes at those checkpoints.
These records and the frozen helper bind the known build-tree isolation;
they are not continuous monitoring of every process on the host. Per-thread
states are helper assertions; serialized records retain process states,
thread IDs and cumulative CPU ticks. The corrected complete matrix is the
only full-matrix performance evidence eligible for the adoption decision.

## Correctness and reproduction

The retained dependent path is the state oracle for twelve transition
fixtures, bit truncations, output bounds and 9/10/11/15-bit literal codes.
Tests compare errors, the complete output buffer, logical bit position,
distance ring, and current/previous/countdown state for all three block
types. Public fixtures exercise the 128/129/256-tree tier boundaries.
The invalid-symbol test covers dependent and independent dispatch and
output guards on both native and WASI targets.

```sh
zig build -j2 test-br-wide9 test-br-wide9-wasm \
  test-br-wide-tiers test-br-wide-tiers-wasm \
  test-br-literal-pair-diagnostics test-br-literal-pair-diagnostics-wasm \
  -Doptimize=ReleaseSafe --summary all
zig build -j2 test-br -Doptimize=ReleaseSafe -Dcpu=skylake+pku+sgx --summary all
zig build -j2 check check-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx
```

The frozen prototype full Brotli ReleaseSafe suite passes 1,795/1,796 tests
(one skipped), with 9/9 build steps. Integrated Native/WASI narrow gates pass
36/36 build steps, 85 native tests, and actual WASI groups of 25/23/37 tests.
An earlier expanded WASI gate exposed an old test calling the native aligned
wrapper directly; changing the test to use platform dispatch fixes that
compilation failure without changing production code. The failed log is retained.
Whole-library `check check-wasm` then exited 0 in both default and ReleaseSafe
modes: each completed 434/434 steps and 180/180 tests. The commands, logs and
exit statuses are bound in `final-build-validation.json` in the archive.

To verify the published evidence without rebuilding the probe, downloading
fixtures or running timed tests, replay the archive from the repository root:

```sh
python3 docs/performance/br/wide9-independent-20261210/verify.py --negative-tests
```

An initial loader-unpinned screen is invalid for acceptance and remains a
separate epoch. The verified initial screen, PMU, complete matrix and final
integration all have distinct executable/source bindings; their samples must
not be pooled. Archives omit executable and corpus/wire payloads.

The next structural candidates are independent wide10 and paired-wide
literal blocks, with separate error-state handling and complete control
matrices. The existing `src/br.zig` split plan in
`docs/performance-first-architecture.md` remains in force: focused tests live
in `src/br/decoder/wide9_independent_tests.zig`; a future prepared-kernel
extraction must preserve generated code and pass its own complete A/B.

A broader, unmeasured follow-up is an active-block UTF-8 tree map. The current
`valueUtf8Clustered` reads two byte-class tables, combines them, then indexes
the 64-entry context map. UTF-8's second-byte class has four values, so a
1,024-byte `[4][256]u8` table can compose the first-byte class and context-map
lookup while preserving every byte pair. This could shorten a dependent lookup
chain on context-dependent text, which the present CI specialization does not
cover. The standalone 1 KiB prototype matched the scalar oracle for all 65,536
byte pairs on each of eight maps. Its narrow native ReleaseSafe and actual WASI
suites both passed 11/11. It is not on the production path and has no timing
result. A pilot must include the cost of preparation and frequent block
switches, preserve dictionary/copy/error progress, explicitly bound the extra
workspace, and pass the complete matrix. Previously
rejected reservoir-local/context-mode-inlining experiments remain rejected.
