# Native Zstd CPU diagnosis before the next kernel experiment

The saved CPU profiles point to sequence-field decoding and match-source
loads as useful targets for the next native kernel experiment. The separate
Huffman consumer remains material on `sao`. Complete-lookup construction
has a much smaller sampled share. These are diagnostic observations;
this package establishes no throughput improvement or libzstd ranking.

## Cycle samples

Each workload has three independent process draws. Percentages below are
weighted by the saved cycle-sample period and use **all periods in the Vort
binary** as their denominator. That binary also performs guards, SHA and
other harness work. The denominator excludes the reference library and
unresolved kernel samples. Self samples do not include a function's callees.

| Workload and self symbol | Share of Vort binary period across three draws |
| --- | ---: |
| sao full L3 cold: `decodeFourStreamHuffmanReservoirNative` | 25.77–26.03% |
| sao full L3 cold: wide sequence executor | 17.87–21.39% |
| sao full L3 cold: `readModeSequence` | 15.54–16.91% |
| sao full L3 cold: dense sequence executor | 8.76–10.59% |
| dickens 1 MiB L3 reused: dense sequence executor | 62.35–75.06% |

There are 6,743 `sao` and 789 `dickens` cycle samples. The dense and wide
functions contain sequence fields, offsets and copies; their self periods
must not all be attributed to one operation. Existing source mapping and
full disassembly locate repeated short-match source loads at `0x12b804c`
(wide) and `0x12b8f25` (dense). Their corresponding stores are `0x12b8051`
and `0x12b8f2a`. The two exact baseline function disassemblies are retained
under `assembly/` in the raw package. Source-line attribution alone does
not establish the cause of a stall.

## Filtered load samples

A separate PMU pass samples retired loads with a configured latency threshold
of 30 cycles. There is one process draw per workload: 2,021 `sao` and 237
`dickens` samples. The following counts describe those **filtered, observed
loads**, not all loads or cache-miss rates.

| Workload and load PC | Observed samples | L3 hit | LFB/MAB hit | L1 hit | L2 hit | Mean saved load weight |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| sao wide source `0x12b804c` | 185 | 128 | 44 | 10 | 3 | 55.28 |
| sao dense source `0x12b8f25` | 92 | 62 | 22 | 7 | 1 | 54.15 |
| dickens dense source `0x12b8f25` | 68 | 41 | 16 | 9 | 2 | 52.69 |

The L3-hit observations support testing bounded match-source lookahead.
They do not establish how much a prefetch would save. The saved load weights
are PMU measurements; they are not RSS or codec memory consumption. The
separate cycle and filtered-load distributions are never combined into one
performance estimate.

## Lifecycle, source and host

Both workloads use the exact frozen Silesia L3 wire and plaintext hashes in
[metadata.json](metadata.json). Each child runs two warmup and ten measured
pairs, twenty decodes per participant per pair. Cold uses `decodeFrameInto`
and `ZSTD_decompress`; reused uses `NativeFrameDecoder.decodeIntoSlice` and
`ZSTD_decompressDCtx`. Every child validates output counts, full output,
guards and unchanged inputs. Exact compressed-input consumption is not
measured by this lane.

The probe is the baseline executable from
`8e9f46beab8d882ebae7aa49990653bcabe65f70`, SHA256
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
Current production sources, tools and build inputs are equivalent to that
revision at collection time; the exact Git comparison and current source
fingerprint are recorded in metadata. The probe reports Zig 0.16.0
ReleaseFast, `x86_64-linux-gnu`, `skylake+pku+sgx`, one codec thread and an
i7-10700K. Pinned libzstd is 1.6.0, built with GCC 11.4.0 and
`-O3 -DNDEBUG -march=skylake`, with library SHA256
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.

Collection runs on CPU 7 with sibling 15 outside every observed thread
affinity of the concurrent functional gate. Supervision, perf-sample decoding,
source analysis and packaging run on observer CPU 0. Each launch saves the
gate identity and thread affinities. A gate pidfd guards the sampler's owned
process group so gate termination stops temporary codec sampling before the
pending controls can start. All eight draws finish while the gate remains
live, and the later check confirms the control queue is still waiting.
The host has `intel_pstate`, the `powersave` governor and enabled turbo.
This concurrent development-host context is part of the diagnostic scope.

## Rejected-gate cancellation and preserved scope

The concurrent gate belongs to the independent medium-noalias candidate.
Its complete matrix improves only 0.1906%, and the candidate remains
unadopted. The lengthy Debug full-library attempt is subsequently canceled
to release the queued control and new-candidate work. Zig automatically
restarts the first terminated native test; the build helper and its verified
owned retry child are then stopped and terminated. The original writer
records `full.exit=1`, and its log records the build's `KILL` signal.

The raw archive preserves the exact cancellation receipts, original command,
final partial log, exit and source patch under `cancellation/`. This attempt
provides no full-library success or functional-failure verdict. It is separate
from the measured baseline and from the earlier completed Source release gate.

## Standalone replay

[summary.json](summary.json) retains every decoded symbol period, top-symbol
share and filtered-load aggregation. [raw.tar.xz](raw.tar.xz) contains 86
files: original perf data, decoded sample text, producer commands and logs,
probe reports, exact validator modules, identities and the cancellation
receipts. An internal SHA256 inventory binds all members.

```sh
cd docs/performance/decode/zstd-native-cpu-diagnosis-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check summary.json
```

Replay verifies all eight public-probe reports, commands, completed sampler
states and observed affinities, then recomputes the decoded sample summaries.
It needs no historical checkout, shared library or perf installation.
Resolving the original perf data again requires matching binaries or a
corresponding build-ID cache. Replay validates the saved decoded evidence;
it does not independently resolve PCs, reconstruct manual source attribution,
rerun a codec or establish a causal speedup.
