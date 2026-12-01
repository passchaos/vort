# Wide10 caller and object closure follow-up

Status: partial static proof, no cache, no codec timings, no performance release.
The preceding [object control](../wide10-object-isolation-20261201/README.md)
retains the initial source variants and positive/negative adapter controls.

## Matched harness roots

Both new roots import `tools/decode/compare.zig`, so the scalar and C-object
comparisons use the same `decode.compare.main` and `measureChecked` names.
`br_wide10_scalar_compare.zig` selects the scalar route; the existing object
root selects the independent C payload. The public decoder APIs, harness body,
reference lifecycles and corpus policy are shared.

```sh
zig build -j2 build-br-wide10-matched-compare -Doptimize=ReleaseFast --summary all
```

This step installs the scalar executable and
`zig-out/bin/vort-br-wide10-matched-object-compare`. It does not install over the
old `vort-br-wide10-decode-compare` control. An earlier invocation of the legacy
object build step reused that installation name; the original `d580ab…` binary
was recovered from its unchanged cache copy, verified by full SHA256, and
preserved separately before restoring the original installation path. The new
pair is frozen in its own evidence directory.

The matched build passes 11/11 steps and both untimed `--help` checks exit 0.
`decodeStreamInto` remains 8,667 bytes on both sides. Matching harness names
reduces observed family mismatches from 13 to 11; it does not close their
remaining writable-reference, pointer or indirect-control proof gaps.

## Exact retired specialization

The matched scalar emits native specialization `__anon_38324`, while its
auxiliary specialization `__anon_38312` remains in both binaries. DWARF ties
the former's complete ELF extent to two boolean core parameters with constant
value zero, a `FastReader` pointer, and the standard compressed header. Its
single observed direct caller is the wide10 setup.

`--retired-native-route` accepts one exact native symbol only after these
checks. It records the ELF/body hashes, original DIE rows, abstract parameter
origins and direct caller. It does not exclude a whole family or substitute
anonymous-number matching for a specialization proof. The existing historical
`d0cc…` exception remains bound to its original ELF.

The initial matched report remains unknown. The full public entry's normalized
body matches, but harness references and dependency mappings still need proof.
All static tools keep `performance_authorized=false`.

## Prefix tables and private helpers

The independent read-only CFG audit establishes the four prefix table indices
as bounded by their dominating `AND32 3` definitions. Related paths preserve
the stack slots/registers across the leaf reader calls. The logical reference
windows are 16 bytes; an independent sized OBJECT allocation is not established.
The next tool increment must mechanically recheck that proof on both binaries.

The separately compiled object has 15 function extents. Ownership of duplicate
helpers must be based on its exact code contribution and relocation records.
Matching a family name or ignoring an extra instance is insufficient. Preserve
the object/text/data identities and keep unknown indirect/inline/global proof
gaps explicit.
