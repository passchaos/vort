# Brotli wide10 independently compiled decoder control

Status: experimental, no added cache, no performance samples, full machine-code
isolation **not proved**. The ordinary package still selects its scalar route.
This slice establishes a linked correctness control for future distance reuse;
it is not an accepted decoder optimization or a leadership result.

## Boundary and progress

The scoped comparison and test roots select an independently compiled C object.
It owns the generic wide10 payload and its block/distance helper closure, does
not import `br.zig`, and does not call back into its hot helpers. Shared decoder
types preserve the standard header layout and existing single packed-distance
slot. Layout fingerprints and all 33 stable status mappings are checked across
the object boundary; both object and consumer disable LTO.

The first adapter borrowed the caller's `written` and distance ring directly.
LLVM consequently dropped `captures(none)` for these parameters. The public
`decodeStreamInto` body changed from 8,667 to 8,374 bytes, with stack immediate
`0xe74e0` changing to `0xe74c0`. Its 42 LLVM alloca definitions retained the same
types, order and alignments; DWARF places the difference in temporary/spill/frame
layout rather than a smaller header. Merely retaining the original scalar
specialization in both builds did not restore the body or frame size.

The final `wide10_adapter.zig` lends local progress and ring copies to the
object, then publishes both on success and on every codec error. It preserves
the original output/header addresses, layout check and error mapping. This
restores `captures(none)` for the caller's progress/ring parameters and the
original 8,667-byte body size and stack immediate. The inline control's complete
local normalized `decodeStreamInto` instructions also match. These observations
do not establish complete caller-graph or whole-program isolation.

## Functional checks

Actual Native and WASI linked tests each pass 23/23 (final combined build with
the public smoke executable: 24/24, exit 0). All 55 scenarios compare the scalar
reference, C object and production
adapter: status, reader/header state, written bytes, distance ring, complete
backing buffers and guards. The copy-limit case verifies ring publication even
when `CorruptFrame` occurs after a distance update. Nineteen invalid request
scenarios and all 33 error mappings remain covered.

The object accepts only standard RFC window widths 10...24 before payload
mutation. Invalid widths below four would otherwise underflow the backward
distance limit calculation. The tests include valid copies at widths 10 and
24, plus unchanged-state object/adapter rejection at widths 0, 1, 3, 4, 9,
25 and 31; the original opaque width-32 case remains covered.

The final public adapter also passes all 72 frozen Brotli streams, checking
complete plaintext, guards and fixture immutability without timing. Earlier
shared-type migration checks covered 322 existing decode/memory tests.

Reproduction commands:

```sh
zig build -j2 test-br-wide10-object test-br-wide10-object-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 build-decode-compare build-br-wide10-decode-compare build-br-wide10-smoke -Doptimize=ReleaseFast --summary all
python3 tools/br/wide10_codegen.py --scalar zig-out/bin/vort-decode-compare --object zig-out/bin/vort-br-wide10-decode-compare > report.json
```

## Remaining evidence

Three four-entry relative jump tables and the complete 122,785-byte static
dictionary OBJECT (including terminal NUL) now have checked extents and matching
reference semantics. The earlier tool missed hexadecimal ELF symbol sizes;
the parser now accepts the actual decimal/hex forms and retains original rows.

Full proof still needs exact ownership of duplicate helpers emitted by the
object, caller/callee instance mappings, remaining indirect/inline instances,
and embedded pointer semantics. A family multiset mismatch may denote a private
object instance, a root namespace change or an unresolved reference; it must not
be reported wholesale as an algorithm regression. Keep performance sampling
unauthorized until the relevant isolation proof is complete. Then freeze the
main compilation input before changing the kernel cache and control link
placement separately.

The archived machine adapter comparison predates the final window-admission
guard. Its exact source overlay is preserved separately; it is not a claim
about a newly measured current-source ranking. Functional receipts identify
the post-guard source, and all experiments remain untimed.
