# Retained joint literal models and exact pruning, 2026-12-10

The complete performance matrix and correctness gates qualify this as a
resource/ownership slice under architecture section 10.4. Throughput gains
remain below the 3% target. The candidate preserves
the existing temporal/context policy and complete wires. It does not enable
a deeper temporal candidate or establish reference parity.

## Ownership and eliminated work

The joint planner formerly computed alphabets, code lengths and context-map
encoding while scoring, then returned only a block/context description.
The counted writer rebuilt those results. The retained path now transfers the
complete winning literal model, including exact literal payload bits, to the
prepared writer. Matching completed command/distance state is borrowed too.

Trial and winner arrays swap only on a strict complete-score improvement.
The unretained `chooseAlloc` path remains an independent output oracle.
Production retention follows the existing 8–64 KiB reuse range and standard,
standalone framing constraints. Default temporal search remains eight types;
the retained representation supports at most sixteen types and sixty-four trees.

The original split-plan owner's 64 KiB budget stays in place. A separate
128 KiB model admission includes its descriptor, complete allocated array
capacities and owned map tokens. Publication requires the matching plan to
have transferred successfully. Refusal leaves the model with its caller;
a cached plan without a model still prevents repeated plan search.

Immutable keys bind input/command identity and every relevant plan slice and
shape. Moving a plan descriptor preserves validity. Prepared borrowers cannot
outlive their owners; teardown releases the model before its plan. A borrowed
common preparation must remain ready and match its full existing parameter key.

Direct scratch admission now counts the actual auxiliary element sizes:
`populated` and three assignment arrays require `5*C`, while modes and their
u64 costs require `9*T`. Retained trial/winner arrays are included too.
This is upfront direct-array admission; output descriptors and nested helper
transients are separately charged by the outer hard requested-heap allocator.

## Exact rejection rules

The retained path additionally skips two kinds of losing trial:

- An assignment and tree count identical to the current best describe the
  same histograms, modes and map. Rebuilding them cannot beat the strict tie.
- Once complete tree scores accumulated so far reach the current best full
  score, the remaining nonnegative tree/map costs cannot produce a winner.

Pruning adds no allocation and never publishes a partially scored model.
Five fixed test profiles exercise one duplicate rejection and thirty-three
cost-bound rejections, skipping thirty-four map plans and 115 remaining tree
scores. These counts describe the test profiles, not the full public corpus.

## Preliminary measurements

Baseline: `d93a831`, whose runtime source matches `1e1a545`; the intervening
commit changes documentation only. The preserved baseline executable is bound
by the preceding [counted-joint evidence](../prepared-joint-literal-20261210/README.md).
The measured pruned implementation is saved as `5366fb6`, with all eleven
source identities independently checked against the frozen candidate.
Both binaries use Zig 0.16.0, ReleaseFast, `skylake+pku+sgx`, single-threaded
public allocating calls pinned to CPU 15 of the i7-10700K. The pinned
libbrotli 1.2.0 libraries provide independent wire validation.

The twelve-row screen contains x-ray 16/64 KiB q10/q11, mozilla/dickens 64 KiB
q10/q11, nci/webster 16 KiB q8, and xml/dickens 4 KiB q10. Each row has three
alternating process pairs and five internal timing batches of three encodes.
q10/q11 use the explicit 8 KiB command-state ceiling; q8 retains its default.
No pilot samples are excluded.

| Variant | Eight target rows | All twelve rows | Decision at screen |
| --- | ---: | ---: | --- |
| Retain models only | 1.003441x | 1.000524x | Insufficient throughput return |
| Retain models plus exact pruning | 1.023413x | 1.013813x | Advance to full matrix |

Every screen wire retains its baseline size and SHA256. The pruned screen's
minimum control is dickens 4 KiB q10 at 0.985859x. The unpruned prototype and
its original samples remain part of the experiment record.

The four non-timed q11 resource rows use explicit window 16 and the default
command-state policy, with independent forced-moving requested-heap ledgers:

| Input | Allocations before → after pruning | Peak requested heap |
| --- | ---: | ---: |
| x-ray 16 KiB | 1,963 → 1,499 | 7,028,899 B, unchanged |
| x-ray 64 KiB | 2,827 → 2,435 | 26,329,016 B, unchanged |
| mozilla 64 KiB | 2,584 → 1,966 | 23,358,356 B, unchanged |
| dickens 64 KiB | 2,067 → 1,780 | 24,644,573 B, unchanged |

Allocation counts fall approximately 14%–24%; cumulative requested bytes rise
0.2%–0.7% because retained arrays remain explicit storage. All output hashes,
ordinary/profile ledgers, exact-peak limits, peak-minus-one errors and cleanup
contracts pass. Caller input, diagnostic state and ledger storage are excluded;
this is not RSS or a codec stack measurement.

## Validation and next gate

The formal confirmation scope contains all twelve Silesia inputs at
4/16/64 KiB and q8/q10/q11. Three initial outer pairs per row were followed
by seven additional pairs for each initially failing 4 KiB control:
dickens/webster q8 and xml q10. The additional batches use nine encodes each;
the original batches use three. Every pair has five internal rounds. All
345 formal pairs are retained, with no exclusions. The selected pilots are
archived separately and do not enter the following acceptance statistics.

| Formal scope | Rows | New / baseline throughput geometric mean |
| --- | ---: | ---: |
| q8 control | 36 | 0.995301x |
| q10 | 36 | 1.007044x |
| q11 | 36 | 1.008397x |
| Retention target: q10/q11 at 16/64 KiB | 48 | 1.013495x |
| Complete matrix | 108 | **1.003564x**, 95% CI **[1.001598, 1.004888]** |

All initial and repeated complete wires retain baseline size and SHA256.
The lowest row median is samba 4 KiB q10 at 0.981251x. Thus point-estimate
controls meet 0.98x, while some row confidence intervals extend below it;
this is not a per-row confidence-bound guarantee. q8's overall median-based
geomean is 0.47% slower. The resource reduction is the reason to retain the
slice; the complete matrix supplies only a small throughput improvement.

Compilation, resource measurement and evidence packing were kept outside
formal timing. The full native test process was paused during timing and
resumed afterward; timestamps are retained. Normal system services remained
active. No fixture or executable is added to Git.
The target-only 95% interval is [1.010936, 1.015084]. ELF `.text` increases
2,147,529 → 2,170,105 bytes (+1.05%); the existing counted-context section
remains 32,515 bytes.

Native and actual WASI focused gates each pass 49 tests, including independent
plan/model oracles, exact bounds, moved/stale keys, cap refusal ownership,
allocation-failure sweeps, 128/129-command paths, static dictionary/copy history,
matching common-state use and public q8/q10/q11 parity. A real lower-controller
fixture with explicit literal commands proves cache hits across repeated uses;
the public fixture separately proves model/common use and total-budget limits.

```sh
zig build -j2 test-br-prepared-joint test-br-prepared-joint-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 test-br -Doptimize=ReleaseSafe --summary all
zig build -j2 build-br-planned-encode-bench -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx
```

The existing paired runner in the preceding evidence package drives these
measurements. `package.py` retains original reports and source identities;
`verify.py` replays pairings, intervals, wire identities and all resource
ledgers. The broad correctness gate passes **1,793 tests, with one skipped**,
all nine steps successful and actual exit code zero. `validation.json` binds
the commands, source revision and complete log. Raw `failed command` diagnostic
lines precede the authoritative success summary and are preserved for audit.

The portable package preserves eleven campaigns, all 417 original pairs,
834 process reports and 72 complete resource ledgers. `formal_confirmation`
in `summary.json` is the acceptance scope; the all-data variant pools also
retain selected pilots for inspection. Neither hidden pair removal nor pilot
injection into formal confirmation is accepted by the verifier, including
when the modified statistics and archive hashes are recomputed.

```sh
python3 docs/performance/br/joint-model-reuse-20261210/verify.py
python3 docs/performance/br/joint-model-reuse-20261210/package.py \
  --root /path/to/measurement-epoch --output /path/to/replay-package
python3 docs/performance/br/joint-model-reuse-20261210/verify.py \
  --directory /path/to/replay-package
```

Current source hashes are checked by default; `--skip-current-source` supports
replaying this historical epoch after later source changes. The committed
implementation binding, original benchmark/probe sources and both variant
patches remain in the source archive. Resource producer association is recorded
separately: the resource JSON does not itself attest its executable identity.
