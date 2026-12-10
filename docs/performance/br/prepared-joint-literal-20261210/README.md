# Prepared joint literal candidates, 2026-12-10

This slice separates exact preparation from physical emission for Brotli's
joint temporal/context literal candidate. It retains the existing candidate
plan and strict-smaller arbitration. It does not enable the rejected
[deeper temporal model](../joint-model-screen-20261210/README.md).

Decision: retain this resource/ownership slice under performance architecture
section 10.4. The complete
throughput matrix improves **0.77%**, below the 3% throughput target, while
reducing allocations and physical emissions with unchanged output bytes.
This evidence does not establish reference parity or the complete one-emission
architecture.

## Implementation and contract

`src/br/encoder/prepared_joint_literal.zig` owns the command/distance model,
literal alphabets and lengths, block-switch codes and encoded context map.
Input, commands and the joint plan are immutable borrows for the owner's
lifetime. All allocations use the caller's allocator and its total-budget
wrapper. The initial scope is a standalone final standard-window stream,
at most 64 KiB, 16 literal block types and 64 literal trees. Unsupported
options continue through the existing writer.

Preparation counts the actual header and block switches, weighted Huffman
payload and command/distance extras, including final byte alignment. A
candidate that ties or loses does not allocate or populate its output wire.
A candidate that beats the incumbent writes from the retained state into an
exact-capacity bounded buffer, then verifies the final length. The original
generic writer remains the independent byte oracle.

This removes joint-candidate emissions within the current candidate group.
The complete quality operation still emits other candidates and can replace
an earlier group winner. The architecture's one physical emission per public
operation remains unfinished.

Any later extra temporal model must compete after the existing candidates
finish, or carry an explicit priority favoring every old candidate on ties.
Inserting it before a later old equal-size candidate can change the final wire
despite a locally strict comparison. The next slice must preserve the complete
old winner whenever the extra model provides no size improvement.

## Resource evidence

These four q11 rows use the public allocating API, generic mode, explicit
window 16 and the default command-state policy. They use an independent
requested-heap ledger with forced moving growth. Caller input, the diagnostic
state and the ledger are outside the measurement. This is not RSS or a stack
measurement, and instrumented times are not throughput evidence.

| Input | Physical outputs, before → after | Allocations, before → after | Peak requested heap |
| --- | ---: | ---: | ---: |
| x-ray 16 KiB | 72 → 64 | 2,003 → 1,963 | 7,028,899 B, unchanged |
| x-ray 64 KiB | 96 → 88 | 2,883 → 2,827 | 26,329,016 B, unchanged |
| mozilla 64 KiB | 83 → 71 | 2,645 → 2,584 | 23,358,356 B, unchanged |
| dickens 64 KiB | 50 → 40 | 2,133 → 2,067 | 24,644,573 B, unchanged |

All four final wires retain exact size and SHA256. Ordinary and profiled
allocation ledgers agree, a cap equal to the observed peak succeeds, one
byte below fails with `WorkingMemoryLimitExceeded`, and caller cleanup leaves
zero tracked live bytes. See `resources.json` for identities and contracts.
`memory-probe.patch` records the q11 adaptation of the existing q8 diagnostic.
It uses zero-context hunks (`git apply --unidiff-zero` in an isolated checkout).
`resources.json` retains the exact probe source hash and build argument vectors;
the temporary source imports the existing tracker as an explicit module and
links the same record-optimal object produced by the ordinary benchmark build.

## Throughput campaign

All 108 rows retain exact Vort output size and SHA256 across every process.
The combined result uses 338 retained outer pairs (five internal rounds per
process), including all valid original samples and the focused follow-ups.

| Scope | Rows | New / old throughput geometric mean |
| --- | ---: | ---: |
| q8 control | 36 | 1.000415x |
| q10 | 36 | 1.010993x |
| q11 | 36 | 1.011743x |
| Complete matrix | 108 | **1.007704x**, 95% CI **[1.006041, 1.009477]** |

The weakest row is webster 16 KiB q8 at **0.981822x** (−1.82%), inside the
0.98x control floor. ELF `.text` grows 2,124,425 → 2,147,529 bytes (+1.09%).
The declared q11 requested-heap peaks remain unchanged. These are incremental
resource gains, far short of the architecture's full allocation/peak targets.

The initial three-pair screen put nci 16 KiB q8 at 0.963822x and xml 4 KiB
q10 at 0.969652x. Seven additional independent process pairs per row, with
nine encodes per internal timing batch, were appended without dropping the
originals. The resulting ten-pair medians are 1.002228x and 0.992551x;
their respective 95% intervals are [0.982607, 1.006626] and
[0.980054, 1.007893]. The initial negative samples remain in the evidence.

Exactly one original pair, dickens 64 KiB q11 round 0, overlapped resource
artifact compression. Its timings are excluded and replaced by a fresh pair
with the original iteration count. Its wire identity remains valid. The
exclusion interval and every raw sample are retained; the initial unadjusted
matrix is available separately. Other compilation/tests were stopped during
timing; the full Brotli test process was resumed afterward. Ordinary background
system services remained active, and the recorded governor was `powersave`.

`summary.json` records all row medians and intervals. `samples.raw.json.xz`
retains all 678 process reports and campaign manifests, including the excluded
pair. `resources.raw.json.xz` retains the complete requested-heap ledgers.
`manifest.json` binds their hashes, source identities and section sizes.

Replay the retained samples and all 48 heap ledgers without running a benchmark:

```sh
python3 docs/performance/br/prepared-joint-literal-20261210/verify.py
```

The verifier checks current source hashes by default. For a later source epoch,
`--skip-current-source` still verifies every archived identity, pairing, exclusion,
confidence interval and resource contract. Dropped/duplicated follow-ups, hash
changes, ledger mutations, incorrect budget errors and changed wire hashes are
covered by negative verifier checks.

`run.py` uses the existing public `vort-br-planned-encode-bench`. It retains
five internal samples per process and alternates baseline/candidate process
order for each outer pair. Each sample creates and frees the complete public
encoded output, after an untimed warmup. It verifies exact Vort/reference
wire identity, input hashes, settings, compiler, target, library identities
and CPU affinity before comparing timings.

The declared matrix is all twelve Silesia prefixes at 4/16/64 KiB, q8/q10/q11:
108 rows. q8 is a throughput control. q10/q11 use the explicit 8 KiB
command-state search ceiling; q8 keeps its default policy because that
override is not valid below q10. Vort keeps its automatic window policy and
libbrotli uses lgwin 22. Those reference settings are recorded but this
campaign's acceptance comparison is Vort before/after, not a matched-window
claim against libbrotli.

Both binaries use Zig 0.16.0, ReleaseFast and `skylake+pku+sgx`, single-threaded
codec calls pinned to CPU 15 of the i7-10700K. The baseline is `80a9649`.
The measured implementation is saved in `1e1a545`; source hashes also cover
the focused gate and test additions used to validate the same implementation.
The pinned reference is libbrotli 1.2.0 at
`558fc647cdaf391228d614ca85f711e02e4e583b`, built with GCC 11.4.0,
Release `-O3 -march=skylake`.

```sh
zig build -j2 build-br-planned-encode-bench -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx
python3 docs/performance/br/prepared-joint-literal-20261210/run.py \
  --baseline /path/to/frozen-baseline-bench \
  --candidate /path/to/frozen-candidate-bench \
  --fixtures /path/to/silesia-prefixes \
  --references /path/to/references.json \
  --output /path/to/empty-campaign-directory --rounds 3 --iterations 3
```

The focused repeats use `--names nci --sizes 16384 --qualities 8` and
`--names xml --sizes 4096 --qualities 10`, each with `--rounds 7 --iterations 9`.
The replacement uses `--names dickens --sizes 65536 --qualities 11
--rounds 1 --iterations 3`. Each invocation needs its own empty output directory.
The exact commands and executable identities are in the retained manifests.

Fixtures are named `name.SIZE.plain`; their hashes are bound into the campaign.
The reference JSON has a `brotli` object containing `encoder`, `decoder`,
`common`, and the pinned file hashes. No compressed fixtures or executables
are added to Git.

## Correctness and portability

```sh
zig build -j2 test-br-prepared-joint test-br-prepared-joint-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 test-br -Doptimize=ReleaseSafe --summary all
```

The focused native and WASI gates each pass 38 tests. Coverage includes
allocation-failure cleanup; byte-for-byte generic-writer parity; dictionary
copies and two-byte copies; switches inside literal runs; all four context
modes; empty trees; 128/129 command-cache boundaries; complex command and
distance alphabets; the 64 KiB/16-type/64-tree limit; window bits 10/16/24;
stale option/borrow identity rejection; strict ties, losers and winners; and
complete public q8/q10/q11 wire parity. The WASI gate verifies all three new
test names actually execute. Its configured 8 MiB stack is not a measured
codec stack bound.

The broader Brotli suite passes **1,782 tests, with one skipped**, all 9 build
steps successful and actual exit code 0. `validation.log` retains the complete
focused native/WASI and broad output, including a `failed command` diagnostic
that precedes the authoritative successful summary. The broad run's wall time
includes its intentional pause during benchmarks. Performance binaries were
built separately from tests with identical complete optimization flags.
