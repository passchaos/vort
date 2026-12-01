# Zstd successor-table retention experiment, 2026-12-01

Status: verified experimental decoder candidate, retained on an isolated branch.
Not accepted as a production performance change. The predeclared weak-row
repair gate and dedicated-host acceptance remain unmet.

## Change and actual removed work

The one-shot frame loop already knew when an immediate compressed successor
independently defined all three sequence tables. Several executors ignored
that `retain_sequence_tables` flag and still constructed and published a
large snapshot. The reusable frame loop did not compute the same predicate.

The candidate applies that existing conservative decision at table commits in
Raw mixed, Raw all-FSE, generic, medium/compact, other FSE/Huffman executors
and the reusable workspace. Repcodes preserve their original continuation
commit; Huffman history is preserved separately. Raw/RLE, zero-sequence,
Repeat, reserved and truncated successors keep the established table policy.
No wire encoder, copy width, FSE reader or public signature changes.

Debugger counts on the actual frozen Mozilla 1 MiB/L3 ELF execution establish:

| Per complete Vort frame call | Snapshots | Snapshot memcpy calls | Sum of memcpy lengths |
| --- | ---: | ---: | ---: |
| Baseline cold | 50 | 200 | 1,235,400 B |
| Baseline prepared, including separate priming | 54 | 216 | 1,334,232 B |
| Candidate cold | 8 | 32 | 197,664 B |
| Candidate prepared, including separate priming | 8 | 32 | 197,664 B |

Every call executes all 54 compressed blocks. Candidate lookahead executes
53 times and returns false 45 times. The eight retained snapshots occur only
at block indices `4,26,42,44,48,55,59,61`, where the conservative policy
requires retention. No false-flag or terminal snapshot remains in this wire.

Cold removes 42 snapshots / 1,037,736 B of memcpy lengths (84.0%); prepared
removes 46 / 1,136,568 B (85.2%). Cold's removed snapshots comprise 13 Raw
mixed, 19 Raw all-FSE, nine generic and one medium/compact commit. This is
observed work, not a deduction from the older diagnostic split buckets.

GDB confirms FSE/SequenceTables/optional sizes of 4,112/12,376/12,384 B.
Each observed snapshot constructs three FSE copies and publishes 12,372 B,
for `3*4,112+12,372=24,708 B`. The separate 13,440 B initial frame-state
copy is excluded. These are memcpy length sums, not peak heap, RSS, bus
traffic or throughput measurements. Every GDB runner time is invalid for
performance and is excluded from `screen/` results.

Both ELF images have their own independently extracted and verified direct
call addresses; candidate addresses were not inherited from baseline.
Baseline/candidate SHA-256:

```text
7a1cddaaee9374d2941f723f3463227a6a1737d995dca70eb13c18e05e6d3b61
da12bc0ea87502188996d007720820c5e44189e3079780bb69caf43d04abab9c
```

## Correctness and state contracts

Native/x86/actual WASI focused gates each pass 19 tests. The raw/generic
oracle covers 20,792 execution pairs and 20,688 error pairs; it includes
10,328 real generic pairs, 16 direct Raw all-FSE/medium successful oracle
pairs, and 40 same-kernel retention comparisons with 32 short-output errors.
Only defined Huffman nodes and FSE entries are compared. Final internal
LL/ML/OF cursor normalization differs between the scalar and optimized
kernels by existing design; complete defined state is compared within each
kernel, while full output, reader/remaining and repcodes have scalar oracles.

Independent successor lookahead tests cover all 256 mode bytes, sequence-count
length forms, raw/RLE literals, every relevant truncated prefix, reserved
block kinds, zero sequences and offset overflow. Full-frame regressions
exercise independent tables, direct Repeat and Raw/RLE/literal-only gaps
before Repeat through one-shot and repeated reusable calls with poisoned
outputs and guards. The independent-table fixture explicitly rebases repeat
offsets; independence of entropy tables does not reset repcodes.

All 72 frozen Zstd frames / 288 full decode calls pass the untimed shape
replay against pinned libzstd 1.6.0 and full plaintext hashes.
The complete ReleaseSafe Zstd regression passes **1,491/1,491 tests** with
terminal exit 0; its receipt is recorded in `terminal-receipt.json`.

The first extended frame fixture incorrectly combined standalone repcodes;
it was corrected before acceptance. The added multiline hex loader also
initially failed `InvalidLength` and was corrected without weakening its
contract checks. Intermediate failed logs remain in the capture.

## Whole-call interleaved screen

Both binaries use Zig 0.16.0 ReleaseFast, `skylake+pku+sgx`, one thread and
CPU 15 of the i7-10700K. Both load the same pinned libzstd 1.6.0. There are
18 fixed rows, six balanced external AB/BA pairs per row, and two measured
plus two warmup Vort/reference pairs in each child: 108 external pairs and
216 child reports. Every child verifies complete output, guards, immutable
inputs, fixture hashes, exact lifecycle and actual reference library closure.

| Vort candidate / baseline throughput | Geometric ratio | External-pair 95% interval |
| --- | ---: | ---: |
| Mozilla 1 MiB L3 cold | 1.04414x | 1.02943--1.05905 |
| Mozilla 1 MiB L3 prepared | 1.03910x | 1.03018--1.05108 |
| Fixed two-row target | **1.04161x** | **1.03214--1.05091** |
| All 18 rows | **1.00816x** | Not a full product matrix |

The weakest of 16 control point estimates is 0.99062x (Mozilla 1 MiB L19
cold); none is below the predeclared 0.98x floor. Several control intervals
extend below that floor, so this development-host screen does not exclude a
2% loss on every control. The complete row data and independent arithmetic
reduction are preserved; no samples were removed or retried.

The screen's predeclared target was Mozilla 1 MiB/L3 in both lifecycles,
with target GM >=1.03, confidence excluding parity, known weak-row repair
>=1.20 and a 0.98 control floor. The candidate clears the first target
screen but not the 1.20 repair bar. This host was not a dedicated acceptance
host. Accordingly `performance_acceptance=false` remains unchanged. The
18-row result is not the full codec matrix or evidence of reference parity.

## Decision and next work

Retain this functionally verified candidate and its removed-work proof for
a larger decoder change; do not merge it into the production line on the
strength of this screen. Removing roughly a megabyte of snapshot memcpy
lengths yields only about 4% on the primary weak row. The dominant dense
Huffman/FSE executor in the prior current-source profile therefore remains
the next whole-operation cost to investigate. Repeating the rejected FSE
fill or reader micro-edits is not supported by this result.

No leadership milestone is complete. The goal continues to prioritize decoder
functionality and measured whole-call performance across Deflate/Zstd/Brotli.

## Reproduction and artifacts

The source epoch is `fc2e8e0c` plus the preserved patch and additional files.
Source/build/harness digest at sampling is
`c15f9b99e38fbb3ef18f28d1c3e84b3dd1e22c0142f17083c4d8b92d27f3e07a`.
Full source hashes, extra gate/test hashes, exact fixture/reference versions,
frozen baseline/candidate ELFs and raw paired reports are in `capture.tar.gz`.
`proof.tar.gz` contains the independently verified debugger events and scripts;
`candidate-source.tar.gz` preserves all changed codec/build/test files and patch.
The debugger proof's codec files and ELF stayed constant; its test source
changed while fixture tests were being extended, and that version is separately
preserved. Final test/replay/screen versions have their own source binding.

```sh
zig build -j2 test-zstd-table-retention test-zstd-table-retention-x86 \
  test-zstd-table-retention-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 test-zstd -Doptimize=ReleaseSafe --summary all
python3 docs/performance/zstd/table-retention-20261201/screen.py \
  --manifest docs/performance/modern-decode-current-20261111/manifest.json \
  --baseline BASELINE_ELF --candidate CANDIDATE_ELF --output NEW_DIRECTORY
python3 docs/performance/zstd/table-retention-20261201/verify.py CAPTURE_DIRECTORY
sha256sum -c SHA256SUMS
```

`screen.py` requires a new output directory and writes checkpoints after each
completed row. `verify.py` recomputes all 216 report timings and uses an
independent order-stratified bootstrap; `--live-source` additionally checks
the current source hashes. Raw debugger times are never used by this verifier.
