# Frozen three-codec decode baseline, December 10

This is the complete **7aea36c41805e81e72e309f97d01073e98b33afa** epoch:
216 reference-generated wires, 360 lifecycle rows, and 1,080 raw child
reports. Subsequent diagnostic fixes and wide9 optimization are separate
source epochs. This package does not claim that later HEAD was measured.

| Codec / lifecycle | Vort / reference throughput | Vort time / reference time | Vort MiB/s | Reference MiB/s |
| --- | ---: | ---: | ---: | ---: |
| Deflate cold | 87.66% | 1.14074x | 1122.69 | 1280.70 |
| Zstd cold | 83.76% | 1.19394x | 1171.51 | 1398.71 |
| Brotli cold | 83.66% | 1.19537x | 400.83 | 479.14 |
| Zstd prepared | 85.67% | 1.16722x | 1201.43 | 1402.34 |
| Deflate reference-only prepared | 87.65% | 1.14091x | 1122.91 | 1281.13 |

Each aggregate has 72 fixed rows. Deflate's prepared comparison retains only
the reference decompressor and **is not a matched warmed-lifecycle result**.
Brotli uses the public one-shot state lifecycle; no reset/reuse row is claimed.
The complete aggregate, confidence intervals, weakest rows, API names and
whole-child RSS scope are in [aggregate.json](aggregate.json).

The pinned competitors are libdeflate 1.26 (`92e6a0db9fa8`), libzstd 1.6.0
(`01b7154f1172`), and libbrotli 1.2.0 (`558fc647cdaf`). References use GCC 11.4,
O3/Release and `-march=skylake`; the exact libraries, hashes, revisions and
loader closure are recorded in [manifest.json](manifest.json). The Vort build
uses Zig 0.16, ReleaseFast and `skylake+pku+sgx`. This is one pinned thread on
logical CPU 15 of an i7-10700K, governor **powersave**, turbo enabled. It is a
development-host observation, not an industry-leadership certification.

The twelve Silesia files cover 64 KiB, 1 MiB and full input; each codec has two
settings per input. Iterations are 100/20/1 respectively. Each child performs
two warmups and six order-balanced Vort/reference rounds. Each row retains
the child with the least combined Vort+reference batch time out of three;
all children remain in the archive. Fixed-row, order-stratified paired
bootstrap intervals describe timing variation after this selection, not host,
corpus or child-selection uncertainty. Output length, full output bytes,
guards and unchanged input are checked for every batch.

```sh
zig build -j2 build-decode-compare -Doptimize=ReleaseFast -Dcpu=skylake+pku+sgx
python3 docs/performance/decode/current-baseline-20261210/verify.py --negative-tests
# Optional while the original frozen files still exist:
python3 docs/performance/decode/current-baseline-20261210/verify.py --verify-live --repo .
```

`raw.tar.xz` retains original JSON, RSS/stderr, fixture and source registries,
commands and validator snapshots. It contains no executable or corpus/wire
payloads. Verification recomputes the selection, summaries and intervals from
raw reports; it does not execute a decoder. `pack.py` checks live executable,
reference and fixture hashes and the frozen Git blobs before publication.

The separate literal-coverage evidence adds opt-in semantic replay to locate
wide9 context-independent blocks. Counts from that diagnostic do not establish
pair-table feasibility or throughput. The actual wide9 specialization has its
own paired before/after campaign and must not be inferred from this baseline.
