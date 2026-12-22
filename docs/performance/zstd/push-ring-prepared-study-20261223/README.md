# Zstd incremental push with ring history and prepared tables

**Rejected for production.** In four warm 4 KiB owned-history conditions, revision `028c2493` delivered **1.72329×** the throughput of `273cc7a4` (paired 95% interval **1.71552–1.73087×**). It reached **0.10132×** the throughput of libzstd 1.6.0 DStream (0.10057–0.10205×). Both stable-output controls fell below the 0.98 floor in the first matrix. For both controls the independent long-batch 95% upper bound also fell below 0.98. [Sealed decision](results.json) · [All 20 row estimates and intervals](rows.csv)

| Warm 4 KiB input/output, owned history | Compressed bytes | Base MiB/s | Prepared MiB/s | libzstd MiB/s | Prepared / base |
|---|---:|---:|---:|---:|---:|
| Dickens 1 MiB | 421,399 | 73.70 | 98.68 | 1,032.54 | 1.33892× |
| Dickens full | 4,180,397 | 72.00 | 96.86 | 997.24 | 1.34519× |
| Ooffice 1 MiB | 596,929 | 46.27 | 94.39 | 935.56 | 2.03976× |
| Ooffice full | 3,171,224 | 41.46 | 99.54 | 884.36 | 2.40056× |

| 1 MiB stable output | First estimate [95% interval] | Independent long batch [95% interval] |
|---|---:|---:|
| Dickens | 0.97393× [0.96487, 0.98518] | 0.97316× [0.96969, 0.97742] |
| Ooffice | 0.97359× [0.96550, 0.98542] | 0.97486× [0.97149, 0.97901] |

The two long-batch anchors were Dickens 1 MiB with owned history (1.34463×) and caller-bound history (0.99265×). The prior ring-only clock on `d9bd50d3` has its own 60 paired visits. The baseline, the prepared combination and libzstd were the three directly timed roles in the present matrix. The combination applies the prepared-table patch after the existing ring patch. [Prepared patch](prepared-source.patch.gz) · [Published ring patch](../push-owned-history-screen-20261222/candidate.patch.gz) · [Ring-only measurements](../push-owned-history-screen-20261222/README.md)

## Measurement

The Intel Core i7-10700K ran single-threaded Zig 0.16.0 ReleaseFast code for `skylake+pku+sgx`. The public Vort `NativeIncrementalFrameDecoder.step` and `stepStable` paths and libzstd 1.6.0 `ZSTD_decompressStream` decoded identical checksummed bytes. Warm calls reused a prewarmed context and included session reset. Cold calls included context creation and destruction. Ordinary output advanced in the configured chunks. Stable output used a fixed complete buffer in both implementations. Each role validated every output byte, consumption, production and guards outside the timed span. The reference is bound to its actual ELF, SHA-256 `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`. Its complete historical build flags were unavailable.

The preregistered matrix covered 16 conditions across eight real inputs, including four independent Silesia slices. CPU 6 ran each process after a 200 ms idle precheck on CPU 6 and its SMT sibling 14. Each triplet held the shared lock. Qualifying children had at most 1% sibling activity, a minimum thread CPU / wall ratio of 0.95 and a maximum / minimum frame-time ratio of at most 1.20. Each row accepted six qualified triplets, one for each role order, giving **96/96** across 881 attempts. The triggered confirmation accepted another **32/32** across 381 attempts, with 21 frames per child in each of its four 1 MiB rows. Raw ledgers retain rejected and partial visits and **24,248** measured frames. One initial process exited before decoding at the library-identity assertion. Its stderr and original runner are preserved. The corrected rpath selected the pinned reference for subsequent children.

The estimate paired median frame times in each triplet. The interval resampled accepted visits within each row 10,000 times, then combined the four target rows geometrically. The acceptance rule required a target geometric mean of at least 1.03, a 95% lower endpoint above 1, and every control at or above 0.98. The original and confirmation estimates remain separate. The formal clock ended on 2026-12-23 at 01:41:03 UTC+08. [Per-row measurements, compressed sizes, chunk sizes and lifecycles](rows.csv)

## Allocation observations

A separate audit counted requested bytes and allocation operations at create, first reset, first frame, second reset, second frame and destruction. All 64 conditions (16 rows across four implementations including ring-only) showed unchanged allocator counts and capacities across the second reset and identical frame. Ooffice full with 4 KiB chunks and owned history used 393,008 bytes of requested peak heap for the prepared decoder plus 21,352 bytes of fixed context. Libzstd's 751,400 bytes included its fixed DCtx. The audit excluded external input, output, caller-bound history and tracker storage. Every tracked live allocation was released at destruction. [Per-stage allocation and external-buffer scopes](memory.csv)

## Offline verification and object reuse

Python 3 with XZ support and the `zstd` CLI can restore all **2,475 entries** named in the original manifest and the manifest itself. Its SHA-256 is `48f05e052d54c7626e3fc15e6ce8eb615cf30b2690b46aea23dc00163b721b57`. The default verifier restores each original file, checks every byte digest, recomputes the physical qualification and bootstrap statistics, and checks the 64 allocation traces. The optional native replay runs all four archived implementations over all 16 conditions and repeats each allocation audit with two complete frames. Native replay needs compatible x86-64 Linux and a scratch filesystem that permits loading shared libraries. Replay produces correctness records. The published throughput always comes from the sealed ledgers. [Offline verification receipt](verification-default.json) · [Native replay receipt](verification-replay.json)

The package reuses the ring-only study at `41cfef6c` for the original input archive, allocator-image bases, historical ledger records and ring patch. The buffered-output study at `35c6c36c` provides the four identical slice wires. The source files for those slices are reconstructed from their compressed bytes and checked against their original SHA-256. The published sequence-loop study provides the exact baseline, prepared, C runner and libzstd ELF objects used by the clock. Five byte deltas reconstruct the additional distinct images. Every declared member, dependency and reconstructed archive has a content digest. [Content-addressed object map](storage.json) · [Published slice assets](../push-buffered-output-study-20261223/inputs.json) · [Measured ELF provenance](../push-sequence-loop-study-20261223/storage.json)

Run from this directory with the three published studies in their normal sibling locations. For a separate handoff directory, add `--siblings /path/to/docs/performance/zstd`. Use `--scratch /path/to/tmpfs` to select temporary storage.

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
python3 -B verify.py --replay
python3 -B materialize.py --group original --output /path/to/empty-directory
python3 -B materialize.py --group images --output /path/to/empty-image-directory
python3 -B materialize.py --group inputs --output /path/to/empty-input-directory
python3 -B materialize.py --object bin/candidate.so --output /path/to/new-file
```

The image interface exports the three clock bridges as `bin/base.so`, `bin/ring.so` and `bin/candidate.so`, the C driver as `bin/runner.so`, and the reference as `lib/libzstd.so.1.6.0`. It also exposes the four audit DSOs and the original unresolved C runner. The input interface exports each `<case>.raw` and `wire/<case>.zst`. Individual object exports check the exact byte count and SHA-256 before writing. [Restoration implementation](materialize.py)
