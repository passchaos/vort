# Production medium state and spec aliases, December 14

The candidate gives only the production native medium wrapper explicit
`noalias` state/spec object pointers. Its two production callers own
separate local objects. Public interleaved diagnostics and existing shared
callers retain ordinary alias contracts. The inline body selects an optional
explicit spec at the original spec-read position, preserving early rejection
and error order. It does not change input/output, LZ overlap, dictionary,
in-place or partial-publication behavior and adds no allocation.

The patch applies to `cabf2d7`; its original native code matches the frozen
`8e9f46b` baseline. This candidate does not include any short-copy experiment.
The three-row target geometric mean improves 6.36%; controls reach
1.00056x with no row below 0.98x. It is not adopted while the full native
matrix, portability and repository gates remain outstanding.
[Replayed estimates](aggregate.json)

| Frozen native lifecycle and wire | Candidate / baseline | Selected CPU |
| --- | ---: | ---: |
| Cold `nci` 64 KiB L19 | 1.08562x | 11 |
| Prepared `nci` 64 KiB L19 | 1.10381x | 11 |
| Prepared `osdb` 64 KiB L19 | 1.00396x | 11 |
| Prepared `mozilla` 64 KiB L19 control | 1.00418x | 11 |
| Prepared `x-ray` 64 KiB L3 control | 0.99962x | 1 |
| Prepared `mozilla` full L3 control | 0.99788x | 11 |

The exact frozen plaintext/wires, caller output buffers and matching
cold/prepared contexts use pinned libzstd 1.6.0. Both Vort probes use Zig
0.16.0 ReleaseFast for `x86_64-linux-gnu`, `skylake+pku+sgx`, on one
i7-10700K thread. Each row has eight outer AB/BA pairs, three children per
side and pair with lowest combined-time selection, two warmup and six
measured inner pairs. Points use selected median-time ratios; the archive
also retains the separate conditional paired log-ratio bootstrap.

The first cold `nci` attempt and all four initial `x-ray` attempts fail the
1% SMT activity gate. Only the missing `x-ray` row is resumed after the
initial screen. CPU 6 fails, then CPU 1 qualifies. Every rejected and
selected child remains archived. Each isolation record confirms that
the locally owned Source build group was restored after measurement.

## Validation and code generation

The final ReleaseSafe suite passes 13/13 tests, including 14 actual-fixture
fast/shared comparisons of valid output, prefix/retention, zero/one/short
capacity, corrupt and truncated input, decline, guards and decoder progress.
The final ReleaseFast public probe build completes all 11 steps.

An earlier build was started before the final spec-read-order correction
was frozen. It was stopped, and its patch/log/termination record remains
archived. Only the separately named final test/build receipts and final
source fingerprint bind the measured executable.

The production fast medium symbol has 3,239 bytes, 754 instructions,
188 static stack references and 13 call sites. The baseline shared symbol
has 3,278 bytes, 758 instructions and 189 stack references. Main stack
reservation falls from `0x41a8` to `0x4198`.
These static counts do not independently establish the timing gain.
[Code generation](codegen.json)

The complete 144-row native comparison is running separately over the
same 72 frozen wires and both public API lifecycles. The initial screen
is an incentive to continue that validation, not a parity or leadership
claim. No production commit is included in this package.

## Replay

The archive contains all initial/retimed selected and rejected children,
source/binary identities, the frozen manifest, final and interrupted
receipts, exact patch, helper scripts and process-state records. The
standalone replay needs no historical library or corpus files.

```sh
epoch=docs/performance/decode/zstd-native-medium-noalias-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
