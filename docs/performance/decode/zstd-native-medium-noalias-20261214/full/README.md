# Production medium NoAlias: completed observational native matrix

The completed 144-row matrix shows a 0.1906% geometric-mean improvement
over the frozen native baseline. The cold and reused contexts improve
0.1676% and 0.2136%, respectively. These whole-matrix gains are far below
the repository's 3% default acceptance bar. This evidence package records
a completed comparison; the candidate remains unadopted. The separate
three-row declared-medium screen improves 6.3562% and remains a local
screen result, as archived in the [parent package](../README.md).

| Matched public lifecycle | Rows | Candidate / libzstd | Candidate / baseline |
| --- | ---: | ---: | ---: |
| Cold: `decodeFrameInto` / `ZSTD_decompress` | 72 | 0.836549761458659 | 1.0016759447161674 |
| Reused: `NativeFrameDecoder.decodeIntoSlice` / `ZSTD_decompressDCtx` | 72 | 0.8575204741154652 | 1.0021360990390518 |

The reference ratios describe throughput on these saved, matched rows.
They provide no parity or leadership claim. [aggregate.json](aggregate.json)
contains the replayed estimates, all rejected windows, completion attempts,
independent controls, provenance and validation counts. Exact per-row
compressed sizes, timings and plaintext/wire hashes are retained in
`frozen.json` and `summary-complete.json` inside [raw.tar.xz](raw.tar.xz).

## Both terminal stages remain intact

The first run terminates with `run.exit=2`, a 143-row `summary.json`,
and a 143-row `progress.json.initial`. Its missing row is
`zstd_xml_65536_19_cold`. These original files are archived verbatim.
`complete.py` resumes only that missing row and records a separate
`completion.exit=0` and 144-row `summary-complete.json`; it does not
rewrite the original exit or progress ledger.

| XML 64 KiB L19 cold completion window | Candidate / baseline | Sibling activity | Selection |
| --- | ---: | ---: | --- |
| CPU 1 | 0.9968869194211692 | 15.5477% | Rejected: above the 1% SMT gate |
| CPU 7 | 0.9896998203281228 | 1.4981% | Rejected: above the 1% SMT gate |
| CPU 14 | 0.9999482182642233 | 0.7519% | Qualified |

Two initially qualified rows below 0.98x receive independent physical-core
retests. `dickens` 64 KiB L3 cold qualifies on CPU 2 at
1.0022942598581697x; `reymont` 64 KiB L3 cold qualifies on CPU 13 at
1.0015875001515475x. The final selection has no row below 0.98x.
The original low points and every rejected or selected child remain
available; the 143-row and 144-row aggregates are independently replayed.

## Measurement and identity

The matrix covers all 12 Silesia files, 64 KiB/1 MiB/full sizes,
levels 3/19, and both public lifecycles: 72 identical frozen wires and
144 rows. Both probes use Zig 0.16.0 ReleaseFast for
`x86_64-linux-gnu`, `skylake+pku+sgx`, with a single codec thread on an
i7-10700K. The host is recorded as a development host with observational
results; CPU, power policy and target details remain in the manifest.
Pinned libzstd is 1.6.0, revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC 11.4.0,
`-O3 -DNDEBUG -march=skylake`. Its library SHA256 is
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.

The baseline native revision is `8e9f46beab8d882ebae7aa49990653bcabe65f70`.
The candidate's patch applies to `cabf2d7596ac7af70aa6dfdc96db2bd016170a18`;
the final production patch SHA256 is
`65546e2f004963fb17e290be9047cbcfb3fa6da14cbc855d93b022055eec0b6d`,
and the measured executable SHA256 is
`09940b8a98d6d9140156b4213e8127d79a76723b1be2a87fc2c066da27dccb44`.
The full candidate source fingerprint is preserved in both candidate
receipts. An earlier interrupted build, its command and its pre-freeze
patch are retained separately from the final receipts.

Initial row windows use two outer AB/BA pairs. Independent retests and
completion windows use eight. Each side and outer pair runs three
children; selection uses the child with the lowest combined measured
Vort/reference batch time. Each child uses two warmup pairs and six
measured pairs, with 100/20/1 decodes per batch for 64 KiB/1 MiB/full.
Every child records exact counts, full output comparisons, guards and
unchanged inputs. The point estimate uses selected median-time ratios.
Every saved conditional, order-stratified paired bootstrap is replayed
with seed `0x20261214` and 2,000 resamples. It does not provide a
whole-matrix acceptance confidence interval.

The archive retains 94 sampling batches, 233 row windows, all 3,012 raw
children and 87 rejected SMT windows. Every isolation receipt records the
identified session-owned Source build group paused during sampling and
restored afterward. These timings do not measure allocation counts or
codec peak memory; build-log MaxRSS describes compilation/test processes.

## Production validation and separate test supplement

The final frozen production candidate has terminal exits of zero for:

- `final-contracts`: 13/13 tests, including the original 14 real-fixture
  fast/shared cases.
- `final-build`: 11/11 ReleaseFast public-probe build steps.
- `portable-i386`: 13/13 ReleaseSafe x86 tests.
- `portable-wasm-object`, `portable-wasm-compile`, and `portable-wasm-run`:
  compilation succeeds and all 13 WASI tests pass. The execution receipt
  includes the WASM SHA256 and Node version.
- The final portability queue. Its initial `exit=1`/`FileNotFoundError`
  race while waiting for `run.exit` is preserved under
  `portable-queue-initial.*`.

The subsequent test supplement has 15/15 passing tests and patch SHA256
`1ec9d001677ee7fcc4e57840eaaf5f5b8a97e0dc5380aa5cb6ba8ea55e2157f6`.
It adds 32 admission/error-order cases and 24 established-frame cases,
bringing the direct-helper fixture total to 70. Sequence State keeps the
real first block's known offsets; distinct old frame metadata checks
retention and publication separately. The supplement is excluded from
the measured production executable. Replay applies its exact patch to
the archived frozen source, compares both resulting files, and checks
that the production portion of `src/zstd.zig` is unchanged.

The repository-wide resource-safe gate is managed separately. This
package includes focused terminal receipts and makes no claim that the
whole-library gate passed.

## Standalone replay and packaging

The raw archive has 3,600 files, including a 3,599-file SHA256 inventory,
all matrix/completion raw records, exact sampling and validation tools,
both source/test patches, relevant source snapshots and final/interrupted
receipts. Binaries, objects, caches, libraries, plaintext and wire bytes
are omitted. Replay validates saved commands, identities, every child's
report, selected ratios and intervals; it does not rerun a codec.
The exact archived validation definitions run with file verification
disabled, so historical library, corpus and checkout paths need not exist.

```sh
cd docs/performance/decode/zstd-native-medium-noalias-20261214/full
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check aggregate.json
```

[pack.py](pack.py) reproduces the archive from the original receipts.
It writes only the supplied destination and preserves original file bytes.
Its command was:

```sh
taskset -c 0 python3 pack.py \
  /tmp/vort-zstd-medium-noalias-full.1fbt9w_6 \
  /tmp/vort-zstd-medium-noalias.0r90tv30 \
  /home/passchaos/project-z/vort-zstd-medium-noalias-20261214 \
  /home/passchaos/project-z/vort-zstd-medium-noalias-contracts-20261214 \
  /tmp/vort-zstd-medium-noalias-contracts.patch raw.tar.xz
```
