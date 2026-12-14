# Medium short-copy branch layout, December 14

This trial adds `@branchHint(.unlikely)` to the existing generic fallback
of the medium-only short-copy helper. It preserves every copy instruction,
caller selection, admission limit and test. The patch applies to `147124f`.
All native baseline source and build inputs remain identical to `8e9f46b`.

The three matched targets improve 1.80% at geometric mean and all three
controls stay above 0.98x. The effect remains below the 3% adoption threshold;
the trial is not adopted. [Complete results](aggregate.json)

| Frozen native lifecycle and wire | Candidate / baseline | Selected CPU |
| --- | ---: | ---: |
| Cold `nci` 64 KiB L19 | 1.02719x | 7 |
| Prepared `nci` 64 KiB L19 | 1.02989x | 2 |
| Prepared `osdb` 64 KiB L19 | 0.99736x | 11 |
| Prepared `mozilla` 64 KiB L19 control | 0.99796x | 11 |
| Prepared `x-ray` 64 KiB L3 control | 0.99568x | 11 |
| Prepared `mozilla` full L3 control | 1.00136x | 11 |

The exact plaintext/wires, pinned libzstd 1.6.0, caller buffers, cold and
retained contexts, single-thread policy, i7-10700K and Zig 0.16.0
ReleaseFast `skylake+pku+sgx` target match the preceding trials.
Each row uses eight AB/BA outer pairs and three children per side and
pair, selecting the lowest combined Vort/reference time. Children use
two warmup and six measured inner pairs. The points use selected median
times; conditional paired-bootstrap estimates remain separate.

Six initial cold attempts exceed the 1% SMT limit; CPU 7 qualifies.
Prepared `nci` qualifies on independent CPU 2 after CPU 11 is rejected.
The other four rows qualify on CPU 11. All attempted children and
process-state records remain archived. Only selected qualified rows
contribute to the aggregate. The verified Source build group is restored
after every measurement.

ReleaseSafe passes 12/12 short-copy tests and 13/13 real medium/generic
output-capacity, error, progress and suffix tests. The ReleaseFast public
probe build succeeds. The hint restores short-copy fallthrough, branching
to the generic loop for larger matches. The medium function shrinks from
3,403 to 3,349 bytes. [Code generation record](hint-codegen.json)

The code-generation change has an end-to-end effect in the `nci` screen,
but it does not recover the global variant's complete gain. It does not
establish parity or leadership, and no full matrix or production adoption
is claimed. The next candidate explores immutable state/spec object
boundaries in the production medium loop while preserving public alias
and partial-output contracts.

## Replay

The archive includes all selected and rejected children, exact source
patch and identities, build/test receipts, helper scripts and isolation
records. It needs no historical libraries or corpus files.

```sh
epoch=docs/performance/decode/zstd-native-short-wildcopy-20261214/layout
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
