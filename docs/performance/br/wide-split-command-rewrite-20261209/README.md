# Brotli wide-distance splits and fixed-command writer study

Date: 2026-12-09. The standard-window writer now supports fixed and adaptive
literal, command and distance block splits with the wider postfix-distance
alphabet, including joint temporal/literal-context plans. Previously the wide
route always selected the non-adaptive specialization and rejected these
combinations with `InvalidBlockPlan`.

The change reuses the existing generic writer with separate noinline frames
for its adaptive and non-adaptive specializations. The standard 79-symbol
route is unchanged. The existing rejection of non-exact same-last optimization
on the wide route remains; callers of this route use
`optimize_same_last_distance = false`. Combining distance-context trees with
literal/command block splits remains a separate unsupported writer shape.

## Why this capability matters

Earlier parser experiments suggested a writer-side quality gap, but they did
not hold the reference parser's exact semantic command stream fixed. The new
bounded diagnostic extracts commands from a validated Brotli wire, checks each
literal, LZ copy and static-dictionary word against the original plaintext,
then passes that same command sequence to the production writer. It also
retains complete literal block lengths/types, per-type context modes and the
type/context-to-tree map. Rewritten plans are checked for semantic equality;
all wire bits are accounted for.

For `x-ray` 16 KiB q11, the pinned libbrotli 1.2.0 reference has 1,271 commands,
including 1,269 LZ copies (102 of length two and 955 of length three) and one
static-dictionary copy. The default Vort plan has 310 commands and 309 copies.
Holding the reference commands fixed gives:

| Writer input and policy | Bytes | Literal types / trees | Header bits | Command bits | Literal bits | Distance bits |
| --- | ---: | --- | ---: | ---: | ---: | ---: |
| libbrotli q11 wire | 9,326 | 10 / 22 | 3,502 | 6,408 | 57,126 | 7,543 |
| Default Vort q11 | 10,511 | 8 / 12 | 5,796 | 2,186 | 72,341 | 3,742 |
| Reference commands, Vort's automatic writer | 10,466 | 8 / 8 | 4,780 | 6,305 | 64,020 | 8,596 |
| Reference commands and literal plan, distance `(0,15)` | 9,557 | 10 / 22 | 5,163 | 6,305 | 56,365 | 8,596 |
| Reference commands and literal plan, reference distance `(1,6)` | **9,486** | 10 / 22 | 5,172 | 6,305 | 56,365 | 8,021 |

Distance pairs above are `(NPOSTFIX, NDIRECT)`, not the internal shifted
`ndirect_high` representation. Framing/padding contributes the remaining
bits. Header means the entire compressed-meta-block setup, not just Huffman
tree descriptions. Literal, command and distance categories include any block
switches encountered while reading their respective symbols.

The reference-parameter row failed before the capability change. It now
encodes and decodes correctly. This is a **controlled plan result**, not a
claim that the public q11 encoder automatically produces 9,486 bytes.

The observed decomposition is useful:

- Transplanting the commands alone saves only 45 bytes from the default
  Vort result; matching density by itself does not recover the reference wire.
- Supplying the complete reference literal plan saves another 909 bytes.
  A single 64-entry context map is insufficient: this wire uses ten literal
  block types, not one.
- The wider reference distance parameters save 71 more bytes once they can
  coexist with the literal plan.
- The remaining 160 bytes combine larger setup/distance costs with smaller
  literal/command costs. Vort uses one distance tree here versus the
  reference's two; no claim is made that one remaining component alone explains
  the entire difference.

As another control, the existing Vort joint-context model was rerun on the
reference temporal block plan with its type limit raised to 16. It chose 16
trees and emitted 9,931 bytes on this row. Thus both temporal-plan generation
and subsequent context clustering remain optimization targets. This model
control is not applicable when the reference has more than 16 literal types;
for example, `x-ray` 64 KiB q10 has 19 and returns no model candidate.

## Reference-version correction and current size matrix

The historical `q10-q11-size-20261209.csv` contains reference version
`1000009` in hexadecimal: **1.0.9**, despite the note labeling it 1.2.0.
The new matrix explicitly loads the pinned 1.2.0 libraries from the decoder
reference manifest and verifies encoder/decoder versions and round trips.

All 72 fresh reference sizes match the historical 1.0.9 sizes, and all 72
current default Vort sizes match their historical Vort values. This confirms
the size ratios against the pinned 1.2.0 build without assuming cross-version
wire identity:

| Quality | Rows | Vort bytes / libbrotli 1.2.0 bytes |
| --- | ---: | ---: |
| q10 | 36 | 1.0157496 |
| q11 | 36 | 1.0404117 |

The matrix uses twelve Silesia files, 4/16/64 KiB prefixes, matching quality
and generic mode. Default Vort retains its automatic window policy; the
reference uses `lgwin=22`. Controlled command rewrites use the source wire's
window. This is size/structure evidence, not a matched-memory or throughput
comparison. No new default compression-ratio gain is claimed.

`rows.json.gz` retains all 72 reports, input/reference hashes, command lines,
executable provenance, bit counts, and independent verification records for
**357 rewritten wires**. Raw payloads and binaries stay outside Git. Reference
source revision and build flags are recorded in `manifest.json`.

## Validation

- The new writer contracts cover 54 combinations: postfix bits 1/2/3,
  direct-code high values 0/3/15, and six fixed/adaptive/joint split shapes.
  They use a 262,144-byte back-reference, check exact plaintext and declared
  split/distance fields, and encode twice to check determinism.
- The same contracts execute natively and through the actual WASI test runner.
  Both report 28 tests passed; the combined build reports 11/11 successful
  steps. A small joint case exercises every allocation failure and cleanup.
- Diagnostic contracts cover two- and three-byte copies, static dictionaries,
  exact bit accounting, input mismatch, truncation and allocation failures;
  the focused ReleaseSafe invocation reports 32 tests passed.
- Every successful diagnostic result validates semantic commands and a Vort
  round trip. The archived rewritten wires additionally decode byte-for-byte
  through pinned libbrotli 1.2.0.

The broader gate completed successfully on 2026-12-10:

```sh
zig build -j8 test-br check check-wasm -Doptimize=ReleaseSafe --seed 0x8a503175 --summary all
```

It reports **429/429 steps succeeded; 1779/1780 Brotli tests passed, one
skipped**, with process exit code 0. The original two-worker invocation was
stopped explicitly after the largest compilations to increase concurrency;
the completed invocation keeps its seed, source and ReleaseSafe settings and
reuses successful cache entries. `broad-gate.log.gz` retains the full successful
log. These are the complete Brotli tests plus library/CLI/tool/WASI compile
checks; no full-corpus speed acceptance is inferred from them.

## Reproduce

```sh
zig build -j2 test-br-wide-splits test-br-wide-splits-wasm -Doptimize=ReleaseSafe
zig build -j2 build-br-command-rewrite-probe -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx
taskset -c 15 zig-out/bin/vort-br-command-rewrite-probe input.plain reference.br 11 rewritten.br
```

The diagnostic admits one standard compressed meta-block and nonempty
plaintext up to 64 KiB. It emits JSON and writes the automatic rewrite plus
successful `.context-N.br`, `.joint-N.br`, and `.modeled-0.br` sidecars. Generate
reference input with `tools/decode/fixtures.py` using the pinned libraries and
quality/window/mode above. Reproduction must verify the input and reference
hashes in the archived rows. Instrumented collection is not a timing path.

Next work should improve bounded temporal/context candidate generation while
retaining exact complete-wire arbitration. The writer can now represent the
reference's wider distance parameters together with those plans; it still
needs to discover comparable plans from the input on its own.

The [first follow-up screens](../joint-model-screen-20261210/README.md) test
mode costs, empty-cluster pricing, histogram-based initialization and deeper
temporal budgets. They preserve the production model and identify the need
to retain the old temporal candidate when adding a deeper one.
