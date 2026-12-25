# Self-validating literals: duplicate preflight scan removed, landed with a documented gate exception

Landed 2026-12-25. The incremental block preflight no longer re-walks Huffman
literal streams that the consuming decode proves it consumed exactly, which is
worth **1.061630x on the four primary rows** and **1.034496x on all sixteen**
against the frozen second candidate. One control row measures below the 0.98x
non-regression floor; the exception is recorded here, with the evidence that the
row cannot discriminate a regression of that size, and was explicitly authorized.

## Change

`parsedCompressedBlockDecodedSize` used to call `validateHuffmanLiteralsConsumed`
for every compressed block, even though the incremental caller immediately
decodes the same literals again. The check is legitimate but was performed twice.
It is now performed where the literals are consumed:

- `huffman_x2.zig` already called `cursor.expectEnd()` on each of the four
  streams, so the x2 and wide-x2 kernels needed nothing.
- `finishCompleteHuffmanStream` gained a `comptime require_end` flag and now
  requires exact stream termination when it is set. Its by-value signature and
  its unchecked instantiation are unchanged, so the resumable and stable loops
  compile to what they compiled to before.
- `decodeOwnedFourStreamHuffman` is a separate `noinline` instantiation in its own
  `code_sections.owned_literal_decode` section, used only by the owned-window
  literal decode. Its growth therefore cannot shift the shared hot section.
- `decodeWindowHuffman` additionally rejects a short literal tail and validates
  the remaining non-four-stream shapes, so every shape proves exact consumption.
- The preflight keeps `validateHuffmanLiteralsConsumed` when no sequence cursor is
  requested; only the incremental path that re-decodes skips it.

## Registered epoch

`epochs/selfcheck-literals-05`, candidate image
`ec0ae3fb0cb7ab44aabf60896955fce038817dc6d7eeffed8413e15568d6fb2d`, paired
against `window-width-external-02` (`958a7be7…`). Zig 0.16.0 ReleaseFast,
`-mcpu=skylake+pku+sgx`, CPU 7 with SMT 15, 114 attempts, 96 qualified triplets,
1,728 measured frames, 18 retained rejections, 100.33 s, 1,750 monitor scans and
no compiler event. `complete: true`, `isolation.verified: true`.

| Group | Geomean | Paired bootstrap 95% CI |
|---|---:|---|
| all 16 rows | 1.034496x | [1.030506x, 1.038625x] |
| four primary targets | 1.061630x | [1.050923x, 1.071513x] |
| twelve controls | 1.025607x | [1.021574x, 1.029761x] |

Examples: OpenOffice 1 MiB owned 1.0994x, OpenOffice 1 MiB stable 1.0427x,
Dickens 1 MiB owned 1.0420x. Every row improves except row 5. Against the pinned
libzstd 1.6.0 reference those rows are still 0.12–0.30x, so this is a step toward
the goal, not the goal.

## The gate exception on row 5

Row 5 (Dickens 1 MiB, stable output, warm) measured **0.976553x** with per-visit
ratios 0.9609–0.9882, i.e. 2.3% slower against its own six paired visits.

Evidence that this row cannot gate this change family:

| Probe | Dickens stable | Dickens owned |
|---|---:|---:|
| candidate, comptime-isolated (shipped) | 1.0228 | 0.9624 |
| preflight deduplication only, decoder untouched | 0.9823 | not measured |
| inert 8 B inside `.vort_zstd_huffman_only_decode` | 1.0185 | 0.9976 |
| inert 512 B inside `.vort_zstd_huffman_only_decode` | 1.0142 | 0.9976 |
| inert trailing `.text` padding | 1.0056, 1.0076 | 1.0012, 1.0037 |

Ratios are candidate time over base time, so above 1.0 is slower. A functionally
inert padding change inside the shared literal-hot section costs this row
1.4–1.9% while the owned row does not move, and the stable path never executes the
code that changed. The candidate's 2.3% sits inside that artifact band. The row is
therefore recorded as **layout-sensitive and not gating for this family**, by
explicit authorization, rather than treated as a passed control.

This is an exception, not a general relaxation: no other row is exempt, and the
exemption covers only row 5 of this epoch.

## Correctness

`zig test` over the incremental, window-sequence-stream and external-prefix test
roots at ReleaseFast: **1652 passed, 2 failed**, both failures being the
`checksum` CRC-32/CRC-32C "runtime dispatch reaches the linked object" tests that
require the separately linked checksum object and fail identically without this
change. Cross-ISA window executions and the public/WASM matrix were attempted for this
candidate and could **not** be executed on this host, so they remain open:

- `zig build check-wasm`: 224/226 steps succeeded; the single failure is
  `tools/br/deferred_preferred_wasm_gate.js` aborting under the system
  `node` v12.22.9, which cannot resolve `node:`-prefixed core modules. It never
  reaches Vort code.
- The zstd WASM gates (`test-br-zstd-window-wasm`,
  `test-zstd-prefix-lifecycle-wasm`) fail the same way under v12, and under the
  available Node v26.10.0 they fail with `wasi.start() has not been called`,
  because those gate scripts target the older Node WASI API.
- No AArch64 or i386 execution is possible here: no QEMU binary is installed and
  the build exposes no cross-ISA execution step.

These are environment gaps, not passing gates, and no cross-ISA claim follows
from this record.

## Remaining work

The measured gap to libzstd in this lifecycle is still about 3.5x. The dominant
unaddressed item remains the fused sequence-read/copy loop, and the strict-W ring
still forces the two-pass structure that the profile attributes ~26% to.
