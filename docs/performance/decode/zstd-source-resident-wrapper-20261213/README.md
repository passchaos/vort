# Zstd Source resident adapter and matched libzstd input

The resident adapter gives the staged block executor immutable
compressed bytes while keeping the ordinary `ByteSource` layout.
The same-residency probe lends identical compressed bytes directly to
libzstd 1.6.0 in at most 64 KiB input spans. Vort also gets the stable
backing. Both decoders retain their contexts and use an output callback
with the same 64 KiB write cap. The probe verifies exact bytes,
consumption and guards. [Initial resident-block screen](../zstd-source-resident-block-20261213/README.md)

## Same-residency reference

On the 24 full-file Silesia L3/L19 rows, the resident Vort candidate
reaches **513.88 MiB/s** and libzstd **1,132.90 MiB/s**, a geometric mean
ratio of **0.45360x**. The weakest row is `x-ray` L3 at 0.37650x and the
strongest is `nci` L19 at 0.55576x. Each fixed six-row batch qualifies
on its first window on CPU 1, with sibling 9 at no more than 1% busy.
Each row uses two fresh child processes with interleaved Vort and
libzstd timing inside each process. Both sides decode each full file
once per sample. The libzstd adapter passes slices to
`ZSTD_decompressStream` directly and reports zero read callbacks.
[Matched per-row throughput](aggregate.json)

## Source A/B controls

These independent campaigns compare the candidate to the pinned
`7599828` Vort build. Each cell contains 24 frozen cases. The reference
inside this A/B still uses the original copy-fed adapter.

| Lane | Full file | 1 MiB | 64 KiB | Rows below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Resident input | 1.12493x | 1.14127x | 1.25967x | 1/72 |
| Ordinary callback | 0.91183x | 0.90055x | 0.89998x | 72/72 |

The resident-path outlier is `mr` full-file L19 at 0.96821x. The
registered ordinary callback controls regress by 9.59% geomean.
The Source-to-sink state stays at 19,136 bytes. The generated ordinary
staged executor changes substantially even with that state size
restored. Its dedicated text section shrinks from 7,243 to 399 bytes,
and disassembly shows the hot code calling an outlined `driveFresh`.
The current experiment checks whether restoring the loop's placement
recovers ordinary callback throughput. The archive includes exact
binary hashes, section sizes, call sites and build commands.

Both Source A/B campaigns use CPU 15 and keep 10 resident and two
ordinary callback rejected attempts. The fixture corpus, i7-10700K,
ReleaseFast Zig 0.16.0 target `x86_64-linux-gnu` with
`skylake+pku+sgx`, and pinned libzstd build match the first experiment.
The pinned C reference is revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d` with GCC 11.4.0 and
`-O3 -DNDEBUG -march=skylake`. Per-child RSS covers the whole probe,
including fixtures, both decoder contexts, and output validation.

## Validation and replay

The wrapper passes all 14 focused ReleaseSafe tests. It remains an
experimental patch pending ordinary callback performance recovery.

```sh
epoch=docs/performance/decode/zstd-source-resident-wrapper-20261213
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
python3 "$copy/replay.py" | cmp - "$copy/replay.log"
python3 "$copy/combine.py" | cmp - "$epoch/aggregate.json"
```
