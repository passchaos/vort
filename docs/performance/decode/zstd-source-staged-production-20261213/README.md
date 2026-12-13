# Zstd Source staged block-local execution

Commit `7599828` runs staged compressed blocks with a local output
cursor. It admits the decoded block and frame limits once, then uses
the existing checked growth path when a sequence crosses a limit.
The frame executor publishes history, tables and output after the
whole block validates. The resumable executor and the staged block
executor share the same exact match routine. Staged execution has
its own text section.
[Initial staged screen](../zstd-source-staged-resident-pilots-20261213/README.md)

## Matched default throughput

| Group | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Full file | 24 | 386.31 | **459.60** | **1.18972x** | [1.18468, 1.19498] | 0.40921x |
| 1 MiB plaintext | 24 | 409.79 | **494.43** | **1.20656x** | [1.20380, 1.20928] | 0.38083x |
| 64 KiB plaintext | 24 | 379.53 | **457.53** | **1.20553x** | [1.20306, 1.20799] | 0.34397x |

Every target row improves by at least 1.06571x. Both sides use
identical workspace capacities, warmed retained contexts and 64 KiB
Source and sink callback caps. The fixed Silesia L3 and L19 wires are
the same as the previous comparison, using `795c142` as the measured
baseline and pinned libzstd 1.6.0 as the reference. Vort uses Zig 0.16.0
ReleaseFast for `x86_64-linux-gnu` and `skylake+pku+sgx`. All measurements
run on one logical core of an i7-10700K. Exact output and source
consumption, callbacks, workspace capacities, compressed sizes, wire
digests, RSS and executable identities are recorded in the archive.
[Target and control aggregates](aggregate.json)

## History controls and layout

| History-backed group | Rows | First candidate | Separate staged section | Separate section 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Full file | 24 | 0.99128x | 0.99310x | [0.98958, 0.99670] |
| 1 MiB plaintext | 24 | 1.01221x | 1.00865x | [1.00630, 1.01104] |
| 64 KiB plaintext | 24 | 1.00571x | 0.99771x | [0.99569, 0.99975] |

The first candidate's full-file history-backed `dickens` L19
control reached 0.97653x across 34 outer process pairs and 0.97825x
across the 32 independent pairs. Those estimates include the first
eligible row in an otherwise aborted isolation campaign.

The adopted candidate retains the baseline history initialization
and match calls. Its linear and wrapped executors retain the same
normalized instructions, jump tables and terminal helpers. Shared
ELF functions and data still move. The original and revised
comparisons establish the throughput of their complete binaries.

The new default target uses CPU 5 and the history controls use CPU 7.
The probe selects the first eligible attempt for each fixed batch
at at most 1% SMT sibling activity. Target and history retain 11
and nine rejected attempts. All five initial low rows plus
`dickens` L19 were repeated on CPU 4 with four AB and four BA
process pairs each. The six point estimates clear 0.98x. The
weakest repeat is 64 KiB `webster` L19 at 0.98784x, with interval
[0.98211, 0.99291]. Full-file `osdb` L19 goes from 0.87785x to
0.99411x and the historical `dickens` L19 goes from 0.99321x to
1.01015x. Both original estimates remain in the archive.
[Controls and complete repeat estimates](aggregate.json)

## Short match coverage

The frozen-wire census validates the FSE tables, sequence bitstream
end, per-block decoded length and plaintext hash against the pinned
reference. For `x-ray` 64 KiB L3, 1,636 of 1,649 matches are
non-overlapping 3–15-byte matches inside the active block. The same
count is 7,066 of 7,172 for `dickens` 64 KiB L3 and 322,822 of 473,932
for `ooffice` full-file L3. The staged binary uses a variable-sized
`memcpyFast` for this in-block match branch. The census and independent
replay are archived to establish the coverage for a fixed-size copy
experiment.

## Validation and replay

The staged cap regression lends a 1,042-byte staging slice to a
1,026-byte regenerated block. It checks the configured-cap error,
the format-cap error, and their order when both are exceeded.
Rejection comes before the next literal-page refill and retains
the published output, input checkpoint and history guards.
Pinned libzstd verifies the expected bytes of the 2 KiB-window
fixture. The native Source sink ReleaseSafe fixture passes all 14
cases. The 520-test Source and history gate passes on native,
i386 and WASI.

The committed rebuild and timed probe share the same ELF program
headers, allocated section bytes and load addresses. The probe's
file-level difference is limited in load segments to its ELF
section-header-table offset. The caller-buffer comparison probe
retains the baseline runtime image.

The post-rebase native run covers all 6,268 root indices. Debug passes
6,264 with two skips. Both delegated Brotli resource cases pass in
focused ReleaseSafe builds. Seven auxiliary native tests pass.
Each of the three pinned libzstd differential runs passes 11 steps.
The combined `check check-wasm` gate passes 568 steps and 240 tests.

Run from a Vort checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-staged-production-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay-staged-adoption.sh"
python3 "$vort_copy/validation/native-coverage.py" "$vort_copy/validation" |
    cmp - "$vort_copy/validation/native-coverage.json"
```
