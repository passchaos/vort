# Zstd decoder execution coverage

`vort-zstd-decode-coverage` records actual execution events from one public
whole-buffer decode. It reads an existing compressed file and an expected
decoded file; it does not encode a replacement fixture. Instrumentation is
enabled by this executable's root module. Ordinary library roots compile
the callbacks out.

```sh
zig build build-zstd-decode-coverage -Dcpu=skylake+pku+sgx
zig-out/bin/vort-zstd-decode-coverage \
  --input expected.plain --encoded-input existing.zstd \
  --lifecycle prepared --output coverage.json
```

`cold` calls `zstdDecodeFrameInto`. `prepared` creates a reusable
`ZstdNativeFrameDecoder`, primes it once without recording, checks that
output, then records one `decodeIntoSlice` call. Each input is limited to
256 MiB. Record storage is allocated before decoding and belongs to the
diagnostic caller; recording allocates no heap memory in codec loops.

The report covers actual LargeFour Huffman calls, X1 reader admission,
reservoir entry, executed eight/five batches, tail batches, and five named
sequence implementation acceptances. A batch is one iteration of its
four-stream bulk loop; tail counts are separate, per-stream five-symbol
iterations. An ordinal identifies a Huffman call. Sequence counts identify
accepted implementation calls, not the number of sequences or frame blocks.

X2 and declined calls do not observe X1 reader/reservoir state. Their
corresponding fields are `null`. Other decode routes and X2 internal
reservoirs are outside scope. The Source facade is also outside this CLI's
scope; shared Source finish helpers do not establish a LargeFour observer
call boundary. A report with zero LargeFour calls can still be a complete
report of this declared scope.

Every decode checks full output byte equality, exact output size, both
64-byte destination guards and both original input snapshots. The report
binds input, encoded input, decoded output and executable SHA256, build and
CPU provenance, and a single codec thread. An output path that aliases an
input or the executable is rejected, including symbolic and hard links.

`--max-records` defaults to 4096 and accepts 0 through 1048576. Overflow,
orphan events, unfinished attempts, failed validation or missing executable
identity preserve the captured report, set `complete=false`, and return
exit status 1. A declined optimized call is a terminal attempt, and a
successful fallback can still produce a complete report.

Instrumentation changes execution costs. This tool produces no timing,
throughput or leadership claim. Use a separately identified, uninstrumented
probe for profiling and matched whole-operation benchmarks.
