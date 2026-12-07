# Deflate default admission repair, 2026-11-28

Status: unadopted source repair; focused Native/actual WASI and full library
gates pass. Performance acceptance is pending.
This is part of the three-codec functionality/performance goal,
not a claim of historical recovery or competitor parity.

The [original diagnostic](stream-resources-20261127.md) binds source registry
`beb79f99ed3809717dee3d3a3438247f835c45f012bfbb3aeab6cab6e6b0955f`.
Its unchanged 54-row/two-round default stream screen completes all 216
children but rejects 27 row points below 0.98. Equal-row throughput is
0.93178920x; zlib/gzip Fixed structured 4 KiB output1 rows are about 0.568x.
Those originals and the pre-codec metadata failure remain frozen separately.

This new source removes repeated work while retaining the resource and failure
progress functionality:

- Raw-module factories lend a private step bridge to zlib/gzip templates.
  The wrapper must complete its full caller-window borrow check and resource
  admission first. Only its current input/output suffixes reach the bridge.
- The bridge reuses that alias check only with no Lease, null raw/wrapper
  cap/profile tuples and two untracked caller allocators. It re-evaluates
  these conditions on every call. Public raw `step`, `stepDetailed` and
  `stepScopedDetailed` always perform complete raw borrow admission.
- Input/block-target/output checks, count bounds, resource tuple guards, live
  publication checks and sync/history trimming retain their original order.
  The bridge exposes no public unchecked method, writable flag or token.
- Progress submission calculates every nonzero checked count before any
  checksum or counter mutation. Zero input skips checksum and input-count
  updates; zero output skips output-count updates. Failure progress is still
  submitted before propagation.
- Ordinary `step` calls the same checked implementation directly rather than
  constructing an immutable detailed outcome and immediately unwrapping it.
  `stepDetailed` still captures its exact failure progress, and wrapped raw
  failures still carry the prefix needed for checksum/progress commitment.
- After the original admission, a nonempty pending queue with zero available
  output returns `need_output` without add-zero or zero-length copies.
  Calls with no pending bytes may still accept input or advance finish.

Alias reuse is a private compile-time specialization selected by a per-call
guard. Generated text, inline/stack scope and whole-operation memory must be
measured; source-level work removal alone does not establish a win.

Validation must execute both Native and actual WASI stream-resource, encoder
borrow and wide-counter gates, plus transition/next-member/clone coverage and
the new direct public scoped admission contracts. The usual full
`test check check-wasm` gate remains required before acceptance.

Fresh performance evidence must retain all six encoders, all original input
and output schedules, all 54 diagnostic rows and the original 0.98 floor.
The two-round diagnostic has no CI and cannot authorize adoption. The
270-row/six-round formal controls and resource observations remain required;
all point and simultaneous lower floors must pass. No old sample, release or
source-ready flag may be reused as success for this new source.

## Observed v1 functional gates

The six focused gates completed with actual exit0, **37/37 steps** and
**124/124 Native tests**. Stream resources pass17/17, including the new direct
public scoped admission rejection/recovery contract. Encoder borrow gates pass
for Deflate, Deflate64, Brotli and Zstd; the wide Deflate counter gate passes.
The actual WASI streaming, four-family borrow and wide artifacts return0.

The complete2,268-file source registry is
`e0853bd8b303ef5dae29a6b7f4f861bcaa02e1c2681b2b5a15d04dd48b04bfa1`;
before/after source registries are identical. The WASI streaming artifact SHA is
`b33d5899f4a56ba1129b969abf3c1296de627460be6e6d9968ccc45c325cf59a`.
Actual command, original stdout/stderr, source registries and returned WASI JSON
are retained under `/tmp/vort-deflate-default-admission-repair-validation-20261128/focused-v1`.

The same-source full `test check check-wasm` run under `whole-v1` completed
with actual exit0: **419/419 steps** and **6109/6111 tests** (two skipped).
Its receipt records unchanged source registry `e0853bd8…` and completion at
`2026-11-27T20:58:32.137821+00:00`. A December1 audit checked the receipt,
terminal build summary and before/after registries; every registered source
file still matches the current worktree byte for byte. The registered ignored
Python bytecode is also present and unchanged.

The separately frozen Deflate-only source `a65b205e…`, excluding the rejected
Zstd fallback prototype, also completed the full gate plus the six focused
Native/actual WASI gates with actual exit0: **444/444 steps** and
**6225/6227 tests** (two skipped), at
`2026-11-27T21:27:45.030548+00:00`. Its original pre-completion proposal and
partial observation still describe their earlier observation times; they are
not terminal gate receipts and remain unchanged. This separate source must
not be substituted for the combined current worktree.

Both actual receipts and terminal logs remain under the validation directory
above. No throughput, memory acceptance or production adoption follows from
these functional gates. The fresh diagnostic and formal controls remain
required.

## Actual final-source diagnostic, December1

The final Deflate-only source `a65b205e…` completed a fresh matched probe build
and all **108** untimed initial streams. Complete baseline/candidate wires
match for every original row, with external full decode, EOF and no trailing
bytes. The original54-row/two-round diagnostic then completed with actual
exit0: **108 pairs / 216 children / 21,600 complete timed stream lifecycles**.

The equal-row throughput GM is **0.9754539168309233x**, with **22/54** rows below
the unchanged0.98 point floor. Gzip Fixed structured4KiB/output1 is
**0.664338037728285x**; zlib Fixed for that input/output schedule is
**0.7141625764539486x**. All samples are retained. This is a separate source
epoch from the original `beb79f99…` rejection; their ratios must not be combined
to claim recovery. CI remains null, formal is not authorized and this source
repair remains unadopted.

The [portable failed-screen package](default-repair-screen-20261201/README.md)
preserves every warm/timed raw record, actual build and function-gate records,
inputs and the complete a65 registered source archive. Its independent
standard-library verifier reproduces all108 pairs and54 row values, and a
semantic corruption control rejects a changed pair duration even after the
transport inventory is rebound. Missing baseline source/binary and producer
helper bytes are explicitly outside its offline proof scope.

The next experiment separates admission from one shared execution loop and
moves the default untracked resource shell outside the managed ledger path.
It has its own source identity and functional gates; this failed screen cannot
authorize its timing or adoption. That experiment is recorded in
[the December 2 default-path repair](default-path-repair-20261202.md).
