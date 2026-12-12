# Zstd callback decode baseline, December 12

The paired probe compares `ZstdSourceSinkDecoder.init+pump` with
`ZSTD_DCtx_reset(ZSTD_reset_session_only)+ZSTD_decompressStream` from
libzstd 1.6.0. It decodes the 72 frozen Zstd frames from the
[caller-buffer baseline](../current-baseline-20261212/README.md).
Both sides copy compressed bytes from the same memory-backed source into
their decoder pages and send plaintext through the same memory-backed sink.
The two matrix runs set both callback limits to 64 KiB or both to 4 KiB.
The frame-by-frame correctness and retry gate remains
`run-zstd-source-sink-diff`.

## Results

Measured revision `df7345c0f83ea513221c12687036f5f0fd294fc1`. Each group below
contains all 72 corpus/size/level conditions and 216 isolated children.

| Read and write cap | Vort MiB/s | libzstd MiB/s | Vort / reference throughput | Vort / reference time |
| --- | ---: | ---: | ---: | ---: |
| 64 KiB | 96.77 | 1,252.08 | **7.73%** | 12.94x |
| 4 KiB | 96.67 | 1,230.37 | **7.86%** | 12.73x |

The 64 KiB run ranges from 7.17% for 64 KiB plain inputs to 8.13% for full
files. Across fixtures the paired read-call ratio has a median of 98.25x
with 64 KiB caps and 10.81x with 4 KiB caps. Vort's median physical reads
are 1.00012x the wire length under both settings. Sink bytes match the
decoded size on each side. [Aggregate and fixed-row intervals](aggregate.json)

### CPU cycle sample

An independent `perf record -e cycles:u -F 997` run on `mozilla` 1 MiB L19
with 64 KiB caps, 128 operations per batch and two measured pairs recorded
1,193 samples. The largest self-cycle weights were
`history_workspace.Binding.copyMatch` (31.65%), the source executor's
`executeCompressed` (24.69%), and the sequence transition (16.10%).
The page reader's `ensureBytes` symbol accounted for 1.77% self weight.
The profiling process includes both implementations and validation. Its
separate samples and report are in the archive.

The match copier selects dictionary, ring, staging or newly produced bytes
for each byte. The next measured candidate can split a match at those
boundaries and use bulk copy or forward-overlap copy within each segment.
Preserve dictionary phase-out, ring wrap and block commit tests when
comparing the candidate with this baseline.

## Measurement

- Each side retains its workspaces and output buffers between operations.
  Vort initializes the frame decoder in its retained state and uses two
  64 KiB entropy pages. libzstd resets a retained context and uses a source
  page sized to the read cap and a sink stage of `ZSTD_DStreamOutSize()`.
  Workspace selection, allocation, priming and file reads happen before timing.
- Every decode must consume the declared range and produce the exact plaintext
  length. Each batch checks the complete plaintext, immutable wire bytes and
  guards. A separately validated decode records callback counts and bytes
  and checks each request against its limit.
- Three fresh children per row each collect two warmup and six measured
  AB/BA pairs. Batches use 32, 8 and 1 iterations at 64 KiB, 1 MiB and full
  Silesia file sizes. Each size has two producer levels, L3 and L19.
  The child with the lowest combined measured time represents the row.
  Intervals resample within the selected rows and AB/BA strata on this host.
- The i7-10700K uses one pinned thread on CPU 15, powersave, turbo enabled,
  and Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` with
  `skylake+pku+sgx`. The known build groups are suspended during the two
  runs. Per-row checks record their identities and confirm unchanged CPU
  counters. They resume on exit.
- Byte counts describe the two public callback paths. The retained workspace
  fields describe decoder and page capacities, including
  `ZSTD_sizeof_DCtx` after priming. Whole-child RSS includes both sides and
  the input, output and validation buffers.

## Reproduce and replay

```sh
zig build -j3 -Dtarget=x86_64-linux-gnu -Dcpu=skylake+pku+sgx \
  -Doptimize=ReleaseFast build-zstd-source-sink-compare
python3 tools/decode/zstd_source_sink_matrix.py run \
  --frozen-manifest "$frozen_manifest" \
  --probe zig-out/bin/vort-zstd-source-sink-compare --cpu 15 \
  --max-io 65536 --out-dir "$epoch_64k"
python3 tools/decode/zstd_source_sink_matrix.py run \
  --frozen-manifest "$frozen_manifest" \
  --probe zig-out/bin/vort-zstd-source-sink-compare --cpu 15 \
  --max-io 4096 --out-dir "$epoch_4k"
```

The archive retains both manifests, all raw child reports with RSS and
stderr, selected-row bindings, the original summaries and CSVs, and the
isolation, build and CPU sample records. Extract the archive into a new directory and
run the following from the repository. Replay validates the recorded
evidence and rewrites the two summaries from the underlying child reports.

```sh
python3 tools/decode/zstd_source_sink_matrix.py replay --out-dir "$archive_dir/65536"
python3 tools/decode/zstd_source_sink_matrix.py replay --out-dir "$archive_dir/4096"
```
