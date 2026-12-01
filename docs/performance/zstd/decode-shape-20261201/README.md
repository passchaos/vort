# Zstd whole-frame decoder diagnostic, 2026-12-01

Status: current-source structural validation and physical hotspot diagnostic.
No production decoder change or performance acceptance claim.

`run-zstd-decode-profile --shape-only` validates a supplied dictionary-free
standard frame against the complete plaintext with one-shot Vort, libzstd,
and two calls through the same allocator-backed reusable Vort decoder. Each
call starts with a separately poisoned output; 16-byte guards are checked
after every call. Success JSON is emitted only after validation and complete
decoded-byte accounting. The mode does not enter the benchmark loops.

The finished tool passed all **72 frozen Zstd frames / 288 decode calls**
from the 2026-11-11 Silesia fixture manifest. Two independently constructed
Raw and Raw/RLE/Raw frames additionally verify the accounting boundary and
the exclusion of uninitialized internal observation slots from JSON. Nine
shape failure cases cover mismatched plaintext, truncation, missing/empty
inputs, and incompatible CSV/case/reusable options. The existing three-row
file-backed profile sanity and seven error cases also pass.

## Mozilla 1 MiB, libzstd L3

The plaintext, wire, and libzstd 1.6.0 binary match the frozen manifest hashes.
The wire is 656,529 bytes and contains 81 blocks: 27 Raw and 54 compressed.

| Decoded component | Bytes |
| --- | ---: |
| Outer Raw blocks | 221,184 |
| Outer RLE blocks | 0 |
| Compressed-block literals, including trailing literals | 395,507 |
| Sequence matches | 431,885 |
| Total | **1,048,576** |

The frame contains 18,270 sequences. Its 91 compressed-mode LL/OF/ML
normalized-count signatures are all different; there are zero signature
hits and zero wire Repeat modes. This frame provides no basis for adding
a normalized-content cache.

The JSON reports structural facts, with these explicit scopes:

- Copy counters cover compressed blocks. The separate `byte_coverage`
  includes outer Raw/RLE output.
- Split-path buckets are diagnostic policy classifications. They omit
  literal-only blocks and do not identify every current production executor.
- Table content hits count within-frame normalized-count hashes; they do not
  measure a production cache, bound its replacement policy, or establish
  exact equality after a hash match.
- `blocks.payload_bytes` sums declared block lengths. RLE declares decoded
  length while carrying one wire byte, so this field is not universally a
  count of encoded payload bytes.
- The reusable decoder owns allocator-backed retained storage. This report
  does not claim caller-supplied workspace use or zero allocations.

## Current whole-call hotspot diagnostic

Both lifecycles used the same freshly built `vort-decode-compare`, pinned
libzstd 1.6.0, identical frozen bytes, ReleaseFast Zig 0.16.0, one thread,
CPU 15 of the Intel i7-10700K, and the `skylake+pku+sgx` target.
`perf record -F 997 -g -e cycles:u` observed 1,000 calls per paired batch,
two warmup pairs and two measured pairs. Cold calls compare
`decodeFrameInto` with `ZSTD_decompress`; prepared calls compare
`NativeFrameDecoder.decodeIntoSlice` with retained `ZSTD_decompressDCtx`.
Fixture hashes, complete outputs, guards, unchanged inputs, reference
version and actual loaded library closure passed the existing evidence validator.

| Physical self symbol | Cold process weight | Prepared process weight |
| --- | ---: | ---: |
| Vort dense Huffman/FSE executor | 25.30% | 25.23% |
| Vort compiler-rt memcpy | 8.17% | 9.14% |
| Vort compiler-rt memset | 8.07% | 7.41% |
| Vort Raw all-FSE executor | 4.18% | 3.67% |
| Vort compact no-low FSE builder | 2.65% | 2.83% |
| Vort normalized-count parser | 2.27% | 2.66% |
| libzstd block executor | 28.14% | 27.37% |

Cold/prepared captures contain 2,784/2,794 physical samples. Percentages
use period-weighted self samples of the entire paired child, including
reference decoding, verification, initialization and other userspace.
They are not Vort-only cost shares or causal attribution. Profiled wall
times remain in the raw paired JSON but are not a throughput gate or a
new matrix ranking. This is a development-host diagnostic, not dedicated-host
acceptance evidence.

## Next bounded candidate

Extend existing successor-aware sequence-table retention to Raw mixed and
generic block commits, then evaluate the reusable frame loop. The one-shot
loop already computes `retain_sequence_tables`, but these commits still
snapshot roughly 12 KiB of table state whenever the continuation retains
state. The conservative lookahead proves an immediate compressed successor
independent only when its modes do not use Repeat; Raw/RLE, zero sequences,
malformed and truncated successors retain the current behavior.

First prove actual false guards and executed baseline snapshots. Do not infer
54 skips from zero Repeat modes. Repcodes and Huffman state must preserve
their established continuation semantics. Focused tests must cover direct
Repeat, independent successors, Raw/RLE/literal-only blocks before Repeat,
and malformed/truncated lookahead before whole-call interleaved A/B and
unrouted controls. No speedup is claimed for this unimplemented candidate.

## Evidence and reproduction

The source snapshot records HEAD `bb5fb150` plus diagnostic file hashes and
the tracked diff digest. Source/build/harness hashes have digest
`5469bdb1c92b9b3a8b8eb04dd3f4324cd5fe47205fe2219d140d1237ada6f41d`.
The shape executable SHA-256 is
`e6c24e075e76e968cafb77ed959fa9f845c199da001618223a6ced480bc28631`;
the paired executable SHA-256 is
`7a1cddaaee9374d2941f723f3463227a6a1737d995dca70eb13c18e05e6d3b61`.
The exact artifact hashes in `SHA256SUMS` and `capture.tar.gz` are authoritative.

```sh
zig build -j2 run-zstd-decode-profile -- --shape-only \
  --input /tmp/vort-current-decode-matrix-20261111/fixtures/mozilla.1048576.plain \
  --encoded-input /tmp/vort-current-decode-matrix-20261111/fixtures/mozilla.1048576.zstd.3.wire \
  --name mozilla-1m-l3 \
  --libzstd /tmp/vort-reference-zstd-20261111.uibb6y27/build/lib/libzstd.so.1.6.0
zig build -j2 run-zstd-decode-profile-path-smoke
python3 docs/performance/zstd/decode-shape-20261201/replay.py \
  --manifest docs/performance/modern-decode-current-20261111/manifest.json \
  --executable PATH_TO_BUILT_PROFILE --output OUTPUT_DIRECTORY
python3 docs/performance/zstd/decode-shape-20261201/summarize.py CAPTURE_DIRECTORY
```

The archive contains all 72 raw shape reports, their receipt and commands,
the Mozilla report, source/reference bindings, build and test logs, raw
paired reports, raw perf data, physical symbol samples, and the reduced
hotspot report. All recorded builds, replays, tests and sample exports have
terminal success results.
