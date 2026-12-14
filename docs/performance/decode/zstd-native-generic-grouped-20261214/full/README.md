# Grouped all-FSE generic split: completed observational native matrix

The completed 144-row matrix has a geometric mean of
`1.003150617636951x`, an improvement of 0.3151%
over the frozen native baseline. Cold and reused contexts improve 0.3487%
and 0.2814%, respectively. These whole-matrix changes remain below the
repository's default 3% acceptance bar. This package records the completed
comparison; the candidate remains unadopted and provides no industry
parity or leadership claim.

| Matched public lifecycle | Rows | Candidate / libzstd | Candidate / baseline |
| --- | ---: | ---: | ---: |
| Cold: `decodeFrameInto` / `ZSTD_decompress` | 72 | 0.8373682274874265 | 1.0034870775364764 |
| Reused: `NativeFrameDecoder.decodeIntoSlice` / `ZSTD_decompressDCtx` | 72 | 0.8582773041349926 | 1.0028142705493055 |

Ratios express matched throughput on the saved rows. The reference ratios
do not establish broad performance parity. [aggregate.json](aggregate.json)
contains the replayed estimates, every rejected window, initial and
independent-control selections, source/probe identities and validation
counts. `frozen.json` and `summary.json` in [raw.tar.xz](raw.tar.xz) retain
the exact per-row compressed sizes, raw timings and plaintext/wire hashes.

## Local gains and complete selection

| `sao` L3 workload | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| Full cold | 1.1067782280930738 | 0.7429814825316664 |
| Full reused | 1.1080169229507424 | 0.7417556496892146 |
| 1 MiB cold | 1.1253274388530399 | 0.761730080549793 |
| 1 MiB reused | 1.1235823497193824 | 0.7662068406101379 |

These local gains are distinct from the global change of about 0.3%.
The earlier six-row screen in the [parent package](../README.md) uses
separate eight-pair windows. Its point estimates and sampling scope remain
separate from this full matrix.

The original run terminates with `run.exit=0`, `summary.complete=true`
and 144 selected rows. `progress.json.initial` contains all 144 rows.
Every accepted row satisfies the recorded SMT sibling activity limit of
1%. None of those initial rows is below the 0.98x control floor, so no
independent physical-core retest is required or recorded. Replay derives
that empty retest set from the initial ratios and checks it against the
original `summary.json.retests={}` and `low_after_retime=[]`.
The weakest accepted control is `x-ray` full L3 reused at
`0.9884560514004389x`.

The archive preserves 79 sampling batches, 215 row windows and all 2,580
raw children. Seventy-one windows exceed the 1% SMT limit and are rejected.
Their complete reports, ratios and conditional intervals remain archived.
No rejected result is replaced or removed from the raw package.

## Measurement and identity

The scope is all 12 Silesia files, 64 KiB/1 MiB/full sizes, levels 3/19
and both public lifecycles: 72 identical frozen wires and 144 rows. Both
probes use Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu`,
`skylake+pku+sgx`, with one codec thread on an i7-10700K. The manifest
records a development host, `intel_pstate`, the `powersave` governor and
enabled turbo. These are observational results.

Pinned libzstd is 1.6.0, revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC 11.4.0 and
`-O3 -DNDEBUG -march=skylake`. Its library SHA256 is
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.

The native baseline revision is
`8e9f46beab8d882ebae7aa49990653bcabe65f70`, with executable SHA256
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Candidate revision `b84477ef9cd9c0f7fa45c925150cee56acc15366` has that
baseline as its direct parent. Its exact production patch SHA256 is
`b72c3bc04e7cbf12f466dfe4e6ba7cb4027b33f02875123d72c47b24fe7ce01b`,
and its measured executable SHA256 is
`aa70a205481bed055083e59350ebf6455d5ef6be1f9daeabab7f24be55d542c9`.

Packing checks the clean experiment checkout, its revision and parent,
the exact Git patch, both executable hashes and snapshots of the three
changed source files. The native re-freeze and the earlier fixture-freeze
receipt are retained verbatim. The re-frozen manifest records the baseline
revision rather than a complete baseline source-file fingerprint; this
archive preserves that scope and does not invent a source digest.

Initial row windows use two outer AB/BA pairs. The independent-control
policy would use eight pairs for each initially qualified row below
0.98x; this run has no such row. Each side and outer pair runs three
children, selecting the child with the smallest combined measured
Vort/reference batch duration. Each child records two warmup and six
measured internal pairs, with 100/20/1 decodes per batch for
64 KiB/1 MiB/full. Every child validates exact output counts, full output,
guards and unchanged inputs. Selected median-time ratios form the point
estimates. Every saved order-stratified conditional bootstrap is replayed
with seed `0x20261214` and 2,000 resamples. Those intervals do not establish
a whole-matrix acceptance confidence interval.

These timings do not measure allocation counts or codec peak memory.
MaxRSS in build/test logs describes those validation processes.

## Isolation receipts and separate parent supervision

Every original child isolation receipt contains the same eight historical
Source build groups, all empty in `before`, `paused` and `resumed`.
The sampling guard therefore paused no live process in those groups.
Replay checks that exact recorded state. The receipt does not show that
all unrelated builds or other external activity were absent throughout
the campaign.

The parent thread separately paused its NoAlias ReleaseSafe full-library
group `4016118` during the campaign. Its original
`performance-hold.json` is retained under `parent-supervision/` with its
origin in `archive-provenance.json`. The saved snapshot records process
ownership, five initial members, their stopped states and the performance
tail PID. It contains no terminal resume receipt. This parent action is
distinct from the child isolation guard and does not establish full-run
isolation. Each accepted row remains qualified by its original SMT data.

## Focused validation

The exact frozen candidate has terminal exits of zero for:

- `test`: 13/13 ReleaseSafe native tests, filtered by
  `Zstd generic split known all-FSE contracts`.
- `baseline` and `candidate`: 11/11 ReleaseFast public-probe build steps.
- `x86`: 13/13 ReleaseSafe i386 tests.
- `wasm`: all 13 WASI tests pass, and the structured 32-bit execution
  receipt records exit zero and the WASM SHA256.

Original producer `queue.py` retains the native test and probe-build
commands. Exact portability logs retain their target and runtime results.
The tests compare complete and partial output, symbols, repeat offsets
and bit positions against the checked generic path. Private wide fields
and errors retain checked fallback behavior, as documented in the parent
screen. The separate repository-wide gate is outside this package;
these focused receipts make no full-library gate claim.

## Standalone replay and packaging

The raw archive has 3,074 files, including a 3,073-file SHA256 inventory,
all matrix children and summaries, original producer scripts, exact
validation definitions, source patch and source snapshots, focused gate
logs and the separate parent hold snapshot. Binaries, objects, caches,
shared libraries, plaintext, wire bytes and earlier screen children are
omitted.

Replay checks the inventory, historical commands and identities, every
raw report, deterministic lane scheduling, child selections, ratios,
conditional intervals and final aggregation. It checks that every saved
child, row and batch was visited; child counts are derived from the
archive. The exact archived validation modules run with file verification
disabled and never instantiate foreign-library references. Historical
library, corpus and checkout paths need not exist. Replay validates saved
evidence and does not rerun a codec.

```sh
cd docs/performance/decode/zstd-native-generic-grouped-20261214/full
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check aggregate.json
```

[pack.py](pack.py) reproduces the archive from the original receipts and
writes only the supplied destination. Its command is:

```sh
taskset -c 0 python3 pack.py \
  /tmp/vort-zstd-native-grouped-full.1cnqIG raw.tar.xz \
  --parent-hold /tmp/vort-zstd-medium-noalias-release.lqnwlcb2/performance-hold.json
```

The parent hold is a snapshot that may later acquire a separate resume
receipt; the inventory identifies the exact bytes included here.
