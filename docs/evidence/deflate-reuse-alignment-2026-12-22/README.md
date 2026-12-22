# Deflate scratch-reuse complete-stream alignment repair

This evidence covers a wire-correctness repair on Vort baseline `e3146d052d12469dee4a54a6524ccc883a14225b`. It records the source patch, regression-test source and existing parent-run logs. It makes no throughput, latency, allocation-count or peak-memory claim (`performance_claim=false`). The stored-classifier / stored-16-byte experiment is outside this evidence.

`BitWriter.bytes` contains complete bytes while its final partial byte remains in `scratch` / `bit_index`. The scratch-reuse best-stream path previously compared that incomplete primary length with complete refinement or fallback streams. Replacing `writer.bytes` could leave the primary's pending bits alive; the caller's later flush then appended an obsolete byte to the replacement stream. This distorted candidate length comparison and produced invalid wrapped wire.

The patch seals the non-dictionary primary immediately after its token block, before refinement length comparison, then seals every non-dictionary route before fallback comparison. The dictionary path seals before its fallback comparison. Each helper returns a complete sealed raw Deflate stream. Alignment belongs at these complete-stream replacement boundaries: split/adaptive paths already seal a stream or pack consecutive blocks continuously, so this repair adds no per-block padding there.

The append API documentation states its allocation boundary precisely. Retaining tokens, tables and output capacity avoids warmed planning allocations on eligible retained routes. Other planners, refinement and fallback candidates may still allocate. This repair does not establish a new zero-allocation guarantee for every planner.

The independent old-baseline witness uses the original classifier, level 8 and an 81,920-byte generated input (`640 * 32 * 4`). It copies the first four bytes into anchors 129, 257, 385 and 513 (shift 1). The allocating zlib wire is 7,236 bytes; scratch reuse emits 7,237 bytes and its decode reports `ChecksumMismatch`. The failing probe first verifies that the allocating wire decodes to the complete input. It stops at this first mismatch. The archived generator searches shifts 0 through 63; the fixed run completes all 64 and compares each complete reuse wire with the allocating wire.

| Archived run | Observed result | Scope |
| --- | --- | --- |
| Original-baseline search | 10 passed, 1 failed; expected `OriginalBaselineWireMismatch` | Independent original-base witness, no classifier change |
| Same search after alignment repair | All 11 tests passed | 64 level-8 zlib wire comparisons; successful variants do not run the probe's mismatch-only decoder branch |
| Debug `scratch reuse` filter | All 23 tests passed | Parent-provided configuration; includes new owned, append-prefix and dictionary tests |
| ReleaseFast `scratch reuse` filter | All 23 tests passed | Same coverage in the parent-provided release configuration |

The new test module covers levels 6, 8 and 9. Owned raw/zlib/gzip results compare the complete allocating and reuse wires, then decode the reuse result and compare every input byte (9 combinations). Append tests preserve a five-byte prefix and append two complete streams, checking returned counts and every prior stream (9 combinations, 18 append calls). Dictionary tests use empty, unrelated and first-1,024-input-byte dictionaries for raw/zlib, with complete wire and decoded-byte comparisons (18 combinations).

The real public facade compiled in ReleaseFast and emitted 27 raw/zlib/gzip/dictionary packets at levels 6, 8 and 9. Python zlib 1.3 independently decodes every complete packet to the exact 81,920 input bytes, with eof, unused-data and unconsumed-tail checks. The oracle JSON binds each packet SHA/bytes and the complete decoded SHA. Images, dictionaries and packets remain external. The broad `zig build check` was explicitly cancelled by the controller after its 232 direct aggregate dependencies proved outside this repair's scope; it includes other codecs' tests and benchmark probes. It is recorded as incomplete, with its original log and scope record. Relevant module gates, real public-facade compilation and foreign decoding are the completed validation.

The original seven archives contain UTF-8 text; five parent validation archives add the public-facade emitter, foreign-oracle report and explicit aggregate-check cancellation records. `manifest.json` records original-text and compressed SHA-256/byte counts, the complete baseline revision, current source hashes, exact source-patch generation argv and the generated witness input hash. Every gzip has `mtime=0` and no original filename. No executable, raw input, compressed packet fixture or Git LFS artifact is included. The historical classifier-candidate `probe-stored-reuse-levels.log` is omitted; the independent original-base witness above owns the regression claim.

To inspect an archive, decompress it with a standard gzip reader and compare its uncompressed SHA-256 and byte count with the manifest. Apply the archived `deflate-source.patch.gz` to the named baseline and restore `reuse_alignment_tests.zig.gz` at the manifest's repository path to reconstruct the source delta. The standalone probe imports `alignment-fix/vort/src/deflate.zig` and `alignment-fix/vort/src/lz77.zig` relative to its staging root, which must be preserved or adjusted when replaying elsewhere.

The logs preserve parent-run output and summaries; they do not embed full execution argv, compiler version or CPU affinity. Debug/ReleaseFast labels and the test filter are supplied by the parent task. This evidence-preparation task only read source/logs and constructed/validated text archives on CPU 0; it did not run builds, Zig tests, benchmarks or foreign decoding.

Snapshot created: `2026-12-22T05:25:53+00:00`.

Parent validation update: exact execution commands are recorded as structured argv lists in the manifest; the original logs themselves still do not embed full argv. This correctness repair has no performance claim.
