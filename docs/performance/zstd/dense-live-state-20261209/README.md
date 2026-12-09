# Zstd dense state and copy screens, 2026-12-09

Four candidates for the [next decode wave](../../decode/next-wave-20261209.md)
were implemented, built, inspected, and measured. None qualified for retention.
All production changes were reverted to `946739f`; the patches here are
rejected experiments, not alternative supported kernels.

## Candidates and result

Speedup is baseline Vort time / candidate Vort time; higher is better. Each
group has 16 fixed rows. These are matched-build development-host screens,
not a complete Silesia matrix or dedicated-host acceptance.

| Candidate | Lifecycle | Speedup | Paired 95% interval | Minimum row | Reference drift |
| --- | --- | ---: | --- | ---: | ---: |
| Delay FSE base/next-state loads | cold | 1.010716 | 0.998248–1.023546 | 0.977948 | 0.999697 |
| Carry FSE entry pointers | cold | 0.961581 | 0.958462–0.964978 | 0.911732 | 1.001101 |
| Two ordered 8-byte short copies | cold | 0.992882 | 0.990362–0.995314 | 0.968936 | 0.992065 |
| Two ordered 8-byte short copies | prepared | 0.994865 | 0.987394–1.006466 | 0.970226 | 0.995518 |
| Carry the remaining output slice | cold | 0.970602 | 0.967586–0.973587 | 0.917779 | 0.997008 |
| Carry the remaining output slice | prepared | 0.967582 | 0.963987–0.971005 | 0.918121 | 0.995736 |

No candidate reaches the 3% target. The only positive aggregate includes
parity in its interval, and every group has a row below 0.98. Reference drift
is baseline reference time / candidate reference time, measured in the same
probe processes. In particular, the small word-copy movements should not be
interpreted independently of that drift. The screen is sufficient to stop
these candidates; it does not establish a full-corpus regression magnitude.

- **Late loads:** keep the table-entry pointers live until the extra fields
  have been decoded, then load base/next-state fields at use sites. This
  replaces some scalar lifetimes with pointer lifetimes but increases static
  stack operands and the executed instruction count.
- **Entry cursors:** carry three table-entry pointers between sequences and
  convert them back to FSE indices at state publication. This preserves the
  state transition semantics but adds address maintenance and more work.
- **Word copy:** change only the dense executor's existing `match_len <= 16`
  branch to two ordered 8-byte loads/stores. It adds no branch and retains the
  same 16-byte source/destination bounds. Generated code contains the intended
  scalar moves; the extra instructions do not produce an end-to-end win.
- **Output tail:** carry a remaining output slice, recover the absolute
  cursor only for the cold executor, and preserve error-progress publication
  with a scoped `defer`. This changes ownership of the hot cursor but adds
  slice/address maintenance. The wide executor is unchanged.

## Measurement scope

- Baseline source: `946739f62f178696641f02036d78669df9cb0d91`. All 2,330
  recorded source-file hashes match the preceding frozen campaign.
- **Both baseline and candidates** use
  `zig build -j2 build-decode-compare -Doptimize=ReleaseFast
  -Dcpu=skylake+pku+sgx`, Zig 0.16.0. Each candidate patch is applied alone.
- Reference: pinned libzstd 1.6.0 at
  `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, GCC 11.4.0,
  `-O3 -DNDEBUG -march=skylake`. Binary hashes and the complete reference
  configuration are in `manifest.json.gz`.
- Host: i7-10700K, logical CPU 15, one codec thread, `powersave` governor.
- Frozen Silesia `dickens`, `mozilla`, `nci`, and `x-ray`: 64 KiB and 1 MiB,
  levels 3 and 19. All plain and compressed hashes match the earlier campaign.
- Four outer pairs per row, alternating AB/BA. Each binary runs in a fresh
  child, with six inner Vort/reference rounds after two warmups. Iterations
  are 100 at 64 KiB and 20 at 1 MiB. No build or other benchmark ran alongside.
- Aggregate: mean paired log speedups with equal row weight. Intervals use
  5,000 bootstrap resamples of the outer pairs within each fixed row, seed
  `0x1209`. They do not generalize to unseen files or between-host variance.
- All 768 primary screen reports retain every inner pair. The probe checks
  every iteration's count and each batch's complete output, input immutability,
  and guards. No encoder behavior or compressed sizes change. No isolated
  heap/RSS measurement is claimed.

### Control rebuild audit

The first screen reused the previous probe (`51cce84e…`), built with the
top-level default optimization setting while its codec module is ReleaseFast.
The candidates used the explicit ReleaseFast command above. A clean source
rebuild exposed a different full executable hash, including `.text` and
dynamic-link metadata differences, even though all named Zstd code sections
and their locations match. The four screens were therefore repeated with the
explicitly matched baseline (`b8921a35…`). Only that second epoch supplies the
table above and `summary.json`.

The initial 778 screen/PMU reports, manifest, and summary are retained under
`initial-*` for audit. They must not be pooled with the primary samples. The
initial dense annotation is retained as a routing aid; it is not a new
performance claim for the rebuilt control.

## Mechanism evidence

`summary.json` retains Vort-only cycles, retired instructions, and branch
misses per decode for both `dickens` 1 MiB L19 and `mozilla` 1 MiB L3. These
diagnostics use 300 iterations, six rounds and two warmups. Counters exclude
the reference, clocks, full output validation, and kernel time; they include
the Vort batch loop and userspace counter-boundary overhead. They are not
multiplexed or scaled. The five binaries were sampled sequentially, so cycle
ratios are diagnostic, not an additional paired acceptance result.

On `dickens` L19 the matched baseline retires 16,362,685 instructions per
decode. Late loads increase that by 1.53%, entry cursors by 10.38%, word copies
by 1.33%, and the output tail by 5.69%. On `mozilla` L3 the baseline is
3,981,012 instructions; the increases are 1.49%, 5.45%, 0.42%, and 3.78%.
Thus every attempted representation adds executed work, even where the source
appears to carry fewer values.

The baseline dense executor's wildcopy instance is 2,204 bytes. Late loads
grow it to 2,242 bytes, entry cursors to 2,291, word copies to 2,220, and the
output tail to 2,309. Across both dense instantiations, static stack-address
operand counts are 233, 243, 244, 233 and 248 respectively. These counts include
cold code and are not dynamic spill counts. None demonstrates the intended
reduction in generated work; the PMU reports independently quantify executed
instructions rather than inferring runtime cost from source brevity.

## Validation and next decision

The word-copy prototype's independent byte-at-a-time oracle covers 57,856
combinations of alignment, distance and length, including exact writable
16-byte windows and suffix guards, in ReleaseSafe. The successful named test
is recorded in `word-copy-focused-test.log`. An earlier root-filter invocation
did not discover this test and is not counted as its verification. The other
candidates completed the screen's exact-output/guard checks; no broad
malformed-input or compatibility claim is made for rejected code.

No candidate entered the full acceptance matrix. Production source is
restored, and the installed probe matches the rebuilt primary control. The
existing full gate remains applicable to the unchanged implementation; the
final post-rebase gate and the artifact verifier are rerun for this handoff.

The final `zig build -j2 test check check-wasm --seed 0x6a95162 --summary all`
exits successfully with **426/426 steps succeeded**, reusing the earlier
successful main test run (`final-gate.log.gz`). Both verifier invocations pass
for their separate 768 screen reports and 10 PMU reports.

Do not repeat these four representations or infer that smaller source-level
state automatically gives LLVM a shorter loop. The next Zstd decode candidate
needs a concrete reduction in the generated hot path, supported by Vort-only
instruction/cycle evidence before a larger campaign. The remaining Brotli
q10/q11 writer-side entropy/context gap is a separate, still-open structural
target; it has not been addressed by these decoder screens.

## Reproduction and files

`manifest.json.gz` binds source, fixtures, references, probes, patch hashes,
and sampling settings. `raw.jsonl.gz` contains 768 primary screen reports and
10 primary PMU reports. `verify.py` checks identities, complete-output flags,
pair ordering, medians, bootstrap results and hardware-count summaries:

```sh
python3 docs/performance/zstd/dense-live-state-20261209/verify.py
python3 docs/performance/zstd/dense-live-state-20261209/verify.py --initial
```

To repeat a screen, check out the baseline in an isolated worktree, build and
freeze `base-probe` with the command above, then apply exactly one named patch
and build `<variant>-probe`. Use `tools/decode/fixtures.py` and the pinned
references to regenerate the 16 fixture records from the manifest, verifying
their hashes. Put these records in `screen-fixtures.json`, the reference
configuration in `references.json`, and the two probes in a fresh work folder:

```sh
python3 docs/performance/zstd/dense-live-state-20261209/screen.py \
  --repo /path/to/vort --work-dir /path/to/frozen-work \
  --tag output-tail --lifecycles cold,prepared
```

The replay script rejects a changed configuration or binary when a previous
screen exists. For `late-loads` and `entry-cursors`, use `--lifecycles cold`.
Raw fixtures, probe binaries and perf data stay outside Git; the compressed
evidence package includes all timing samples without adding large binaries.
