# Zstd Source linear-history block-local sequence execution

Commit `795c142` extends the block-local sequence loop to linear
history. The frame executor retains its block transaction boundary.
The linear route uses exact matches from its contiguous history
prefix and keeps a local output position. It shares the ordinary
block initializer with the staged route. The wrapped route continues
to use its specialized workspace initialization. The linear and
wrapped compressed-block executors use separate executable sections.
[Initial linear experiment](../zstd-source-linear-sequences-20261213/README.md)

The first linear candidate allowed the compiler to outline
`initImpl` on the default path. Its default compressed executor
grew from 3,245 to 3,268 bytes and the successful initialization
chain copied 200 more bytes per block. Two controls stayed below
0.98x after repeating the initial 17 low rows. Those were
`dickens` full L3 at 0.97660x and `ooffice` full L19 at 0.97444x.
The adopted candidate uses the same `BlockExecutor.init` entry
for linear and staged output. Disassembly confirms the default
executor is again 3,245 bytes, calls `init`, and uses the baseline
stack reservation and copy sequence. Shared ELF addresses still
move. The archive retains both probe identities and all measured controls.
[Control results](aggregate.json)

## Matched throughput

| Linear target | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Paired 95% interval | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Full-file linear L19 | 4 | 450.29 | 506.06 | **1.12385x** | [1.09909, 1.14472] | 0.43720x |
| 1 MiB plaintext | 24 | 465.48 | 535.23 | **1.14984x** | [1.14682, 1.15294] | 0.41427x |
| 64 KiB plaintext | 24 | 400.87 | 458.40 | **1.14353x** | [1.14027, 1.14634] | 0.34532x |

The full-file group contains `ooffice`, `sao`, `reymont` and `xml` at
L19. `ooffice` and `sao` improve 1.14968x and 1.16981x in this run.
Paired conditions use the frozen Silesia L3 and L19 streams, identical
history and page capacities and 64 KiB source and sink callback caps.
The comparison is single-threaded with warmed retained contexts
on an i7-10700K. Vort uses Zig 0.16.0 ReleaseFast targeting
`x86_64-linux-gnu` and `skylake+pku+sgx`. The reference is the pinned
libzstd 1.6.0 from the previous campaigns. The recorded wires,
callback counts, decoded bytes, capacity checks, process RSS and
candidate build identities are in the archive.
[Measurements and reference identities](aggregate.json)

## Controls

| Control | Rows | First candidate | Shared initializer |
| --- | ---: | ---: | ---: |
| Wrapped, full file | 20 | 0.99631x | 1.00976x |
| Default, full file | 24 | 0.98934x | 1.00362x |
| Default, 1 MiB | 24 | 0.99114x | 0.99749x |
| Default, 64 KiB | 24 | 1.00041x | 0.99753x |

All ten initial low controls of the shared-initializer candidate clear
the 0.98x point-estimate floor on a separate physical core. The
three historical default checks were included in that cohort.
`dickens` L3 and `ooffice` L19 reach 0.98435x and 0.98894x.
`dickens` L19 initially measures 1.02020x and reaches 0.97911x
on the first independent repeat. This prompted two fixed-order
confirmations on two other physical cores. They reach 0.98654x and
1.00907x. All 26 outer pairs pooled geometrically with equal weight
per pair give 0.99367x. The 24 independent pairs give 0.99149x.
All four cohorts and their conditional intervals remain in the
archive. The pooled calculation uses the original paired
throughput ratios.
[Controls, rejected windows and pooled confirmation](aggregate.json)

The 24 default full-file controls reach 34.20% of the co-timed
libzstd throughput. The weakest reference-relative default row
is `ooffice` L19 at 28.77%. These rows keep staged history and provide
the benchmark for testing the block-local loop on the default route.

## Validation and replay

The 520-test native, i386 and WASI Source and history gate passes.
The native ReleaseSafe Source sink fixture checks a nonterminal
linear lease, raw literal refill failure after tentative output,
retry, a subsequent block referencing the recovered prefix, and
the frame checksum. Pinned libzstd verifies the expected 129 bytes
from the same encoded block sequence under a no-checksum header.

The committed rebuild and the timed probe share the same ELF program
headers and allocated section bytes and addresses. The two differing
load-segment bytes belong to the ELF section-header-table offset.
The caller-buffer comparison executable has the same SHA-256 as the
production baseline.

The post-rebase native run covers all 6,268 root indices. Debug passes
6,264 with two skips. Focused ReleaseSafe builds pass both delegated
Brotli resource cases. Two additional native artifacts pass seven
tests. Each of the three pinned libzstd differential runs passes
its 11 build steps.
The complete `check check-wasm` gate passes 568 steps and 240 tests.

Run from a checkout containing the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-linear-init-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay-linear-init.sh"
python3 "$vort_copy/validation/native-coverage.py" "$vort_copy/validation" |
    cmp - "$vort_copy/validation/native-coverage.json"
```
