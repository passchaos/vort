# Counted four-stream Huffman correctness, December 14

The candidate bounds each X1 inner loop by the fourth stream's remaining
output and the shortest of the four independent input offsets. It moves
the four input-bound checks outside each five- or eight-symbol batch.
The archived production patch applies to `c7ef27a382a2883f82fce76d055849a7088cde00`.
The candidate remains on `exp/zstd-huffman-counted`; it has not been adopted.
End-to-end performance sampling is pending the existing serial acceptance
queue. This package makes no throughput, memory-performance, or parity claim.

## Frozen corpus validation

Both existing ReleaseFast probes use Zig 0.16.0, `x86_64-linux-gnu`,
`skylake+pku+sgx`, one thread on the i7-10700K, and pinned libzstd 1.6.0.
The corpus comprises 12 Silesia files, each at 64 KiB, 1 MiB and full size,
with the exact frozen L3 and L19 reference-produced wires. The live driver
checks input, wire and library hashes before execution and rechecks the
candidate source patch and executable hashes afterward.

| Public API route | Validated rows |
| --- | ---: |
| Caller buffer, cold | 72 |
| Caller buffer, retained context | 72 |
| Source, ordinary input and staged output | 72 |
| Source, ordinary input and history output | 72 |
| Source, block-buffered input and staged output | 72 |
| Source, block-buffered input and history output | 72 |
| Source, resident input and history output | 72 |
| Total | 504 |

Each child performs one decode per side in each of two AB/BA rounds with
zero warmup. The probes check full plaintext and guards after each batch,
exact output counts and the selected public lifecycle. Source rows retain
64 KiB entropy pages and read/write caps. The replay checks every row's
command, fixture identity, executable hash, mapped reference library,
validation flags, callback accounting and workspace fields. These runs
occurred on CPU 0 while the preceding repository build remained active.
Their raw durations are preserved solely as part of the probe reports
and are excluded from performance assessment.

The original ReleaseSafe candidate checks returned terminal success:
12/12 persistent-reservoir tests, 13/13 large four-stream tests, and
126/126 Source reverse tests. The ReleaseFast build returned success
for both public probes. Full candidate portability and repository
acceptance remain outstanding.

The audit found that the large four-stream corruption test restored X2
before its invalid-marker assertions. A test-only supplement now executes
the valid guarded-output, insufficient-capacity and all four invalid-marker
checks with both X2 and forced X1. Its reservoir test covers offsets
6/7/13/14, every stream as the shortest input, all eight marker positions,
maximum and variable code lengths, and independent checked Reader prefix
and remaining-bit comparisons across repeated reloads. The two extended
ReleaseSafe suites pass 12/12 and 19/19 tests on CPU 6.

The supplement is preserved in `contracts.patch` and was validated in
`vort-zstd-counted-contracts-20261214`. It changes only the existing tests.
The original performance candidate remains byte-for-byte frozen;
the supplement's separate source registry and build commands are archived.

## Static X1 audit

For a five-symbol batch, maximum consumption is 55 bits; for an eight-symbol
batch at width at most seven, it is 56 bits. Adding at most seven residual
bits leaves the sentinel nonzero and each reload retreats by at most seven
bytes. Bounding rounds by every stream's own offset therefore keeps all
loads within that stream. The fourth output segment is the shortest,
so its bound protects all four output segments and the limit arithmetic.
Symbol order, reload order, reader writeback and stream-end validation
remain the same as the checked baseline loop.

This follows the counted-loop idea in the local libzstd
`HUF_decompress4X1_usingDTable_internal_fast_c_loop`, while retaining
independent stream boundaries. The baseline binary's recorded source
hashes match the two production files on the current main branch.

| Static property | Baseline | Candidate |
| --- | ---: | ---: |
| Function bytes | 2,919 | 3,123 |
| Instructions, including padding | 698 | 749 |
| Conditional branches | 21 | 14 |
| Instructions referencing the stack | 100 | 113 |
| Five-symbol body stack references | 13 | 15 |
| Eight-symbol body stack references | 27 | 25 |

The native and Source probes contain identical candidate X1 function bytes.
Disassembly confirms that the four comparisons moved out of each inner
loop. The candidate also introduces min/division calculations and extra
stack traffic; static branch reduction alone does not establish a speedup.
The archive retains the disassembly, binary identities and capture script.

## Replay

`raw.tar.xz` contains all 504 raw reports and commands, the frozen manifests,
source patch, live validation driver, original focused test/build receipts,
supplemental test patch and receipts, and the exact Python validators.
The replay needs no historical shared
library or corpus files. It validates the recorded reports; it does not
rerun decompression.

```sh
epoch=docs/performance/decode/zstd-huffman-counted-correctness-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```

The performance queue must finish the preceding Source repository gate,
native grouped-FSE matrix and aligned Source comparison before timing
this frozen candidate. Adoption still requires matched end-to-end gains,
non-regression controls, and terminal correctness gates.
