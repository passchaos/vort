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

## Integrated mechanical results

The completed prefix component independently validates all four logical tables
on each side. The original-source comparison now covers 67/67 non-target
instances, with matching prefix-parser bodies and their direct caller mappings.
It retains six observed mismatches, including the old harness namespace pairs.

The current matched comparison also covers 67/67 instances and retains only four
body-multiset mismatches: shared wide10 setup, `decode.compare.main`,
`decode.compare.measureChecked`, and startup `main`/`start.main`. The setup is an
actual dispatch-body change; harness/startup references remain unresolved. The
four families must not be described collectively as algorithm regressions or
as target-only changes. Full isolation and performance release remain unknown.

Current object membership is independently proved for all 15 exact functions,
whole code/data contributions, 64 relocation fields and four merge entries.
The current artifact has a 2,233-byte C entry, versus 2,231 bytes in the prior
profile. Its profile is bound to the current linked ELF hash; other geometry
and relocation checks remain enforced. `objdump -z` prevents zero-byte gaps
from disappearing in the observation, and continuity is checked byte by byte.
The large Debug object that was initially considered is a rejected artifact;
its complete decoded coverage does not establish membership in the linked
ReleaseFast binary.

The integrated tools pass 107 pure-data tests: 31 normalization, 8 exact-route,
35 prefix-bound and 33 object-membership cases. Source/proof hashes and the full
original instructions, CFG, data bytes, relocation expressions and negative
artifact diagnostics are retained in this directory. No codec timing samples
are recorded.
