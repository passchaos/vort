# Zstd Source staged-loop placement screen

This variant adds explicit inlining at the shared staged entry and
fresh sequence loop of the resident adapter. The ordinary staged
ELF section grows from 399 to 4,608 bytes and contains its sequence
loop again. The production section is 7,243 bytes. The normalized
instruction counts are 88, 1,000, and 1,578 respectively. The restored
loop calls the resumable `drive` when its fast precondition fails.
The production executable inlines that cold branch in the same
section. [Outlined adapter and same-residency comparison](../zstd-source-resident-wrapper-20261213/README.md)

The 24 qualified full-file callback controls reach **0.94016x**
geomean against production. Twenty-three fall below 0.98x. The weakest
is full-file `dickens` L19 at **0.89210x**. This rules out adopting
the current inline patch. The measured wrapper with the outlined loop
reached 0.91183x on the same 24 conditions in a separate campaign.
The experiment recovers part of that deficit, with remaining
differences in the generated code shape.

The probe uses the same 64 KiB I/O caps, Silesia L3/L19 frozen input,
equal page and history capacities, i7-10700K, and Zig 0.16.0 ReleaseFast
target `x86_64-linux-gnu` with `skylake+pku+sgx` as the wrapper
screen. The first four six-row windows qualify on CPU 2 with sibling
10 under 1% busy. All eight attempts for the fifth batch miss the
sibling criterion. The six measured rows in those windows are
excluded. No qualified 1 MiB or 64 KiB results are available. The
archived replay verifies all 17 attempted windows. [Exact replay summary](aggregate.json)

The next design should keep the ordinary callback entry and its
transitive hot loop in their existing specialization. Test immutable
input in a separate staged entry whose fallback calls the production
entry. Compare the generated ordinary executor and its hot callees
before running the same callback controls. The longer-term Source
gap also needs work usable with ordinary files. Where the decoder
has already filled an entire sequence range at the original callback
point, experiment with the block-local reader there. For Huffman,
investigate when all four compressed spans can become resident without
changing the first observed callback failure and without increasing
the required workspaces.

## Validation and replay

The explicit-inline candidate passes 14/14 focused ReleaseSafe tests.
The archive includes the exact source patch and build, compiler
section evidence, and raw accepted and rejected timing windows.

```sh
epoch=docs/performance/decode/zstd-source-resident-inline-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/replay-screen.py" | cmp - "$epoch/aggregate.json"
```
