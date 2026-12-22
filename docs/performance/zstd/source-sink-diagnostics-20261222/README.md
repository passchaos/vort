# Ordinary Zstd source-to-sink decode diagnostics

At `f48ce57e`, ordinary callback decoding reached **0.47907× libzstd throughput at a 4 KiB transfer cap** and **0.47075× at 64 KiB**. Each cap covered eight frozen Silesia wires and 32 physically qualified windows. Vort timed `ZstdSourceSinkDecoder.init+pump` and the reference timed retained `ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream`. Both used memory-backed callbacks and one thread on an i7-10700K. Builds used Zig 0.16.0 ReleaseFast, x86-64 Linux, `skylake+pku+sgx`, and default-assembly libzstd 1.6.0 at `01b7154f`. [Baseline measurements](../decode-literal-cap-20261222/README.md#ordinary-streaming-callbacks)

## Callback cost

| 64 KiB cap, level 3 | Source reads, Vort / libzstd | Callback share of whole-decode instruction gap | Share including caller range, paging and publication |
|---|---:|---:|---:|
| Dickens 64 KiB | 69 / 1 | 0.417% | 0.802% |
| Mozilla 1 MiB | 1,829 / 11 | 3.371% | 6.348% |

The calibrated scopes overlap. Dickens spent 1.83 million instructions executing prepared blocks. Mozilla spent 1.66 million preparing block metadata and 4.70 million in execution. The metadata-cursor candidate saved at most 1.93% of instructions across six conditions. Its clock produced zero complete qualified adjacent pairs.

## Where the two Vort APIs differ

The ordinary source decoder used 1,911,278 instructions per Dickens 64 KiB L3 frame and Vort's primed caller-buffer decoder used 919,519. **The denominator here is the 991,759-instruction difference between the two Vort operations.** Precise-IP stack samples attributed approximately 417,163 instructions (42.1%) to literal decoding and delivery, 311,576 (31.4%) to sequence fields, repeat offsets and FSE transitions, and 277,702 (28.0%) to match execution and copying. Other or unresolved lines contributed −14,801 (−1.5%). These category estimates come from sampling. The separate sequence census counted exactly 7,172 sequences, including 7,169 WholePage grouped reads. Census and instruction totals are also available for Mozilla 1 MiB L3 and L19. [Vort API attribution data](sequence-output.tar.gz)

## Segment execution

The first segment executor cut instructions on Dickens 64 KiB L3 by 26.7% and on Sao 64 KiB L3 by 14.3%. Its clock qualified **30/48 pairs**. Dickens reached 1.25803× baseline in six slots. Sao 64 KiB fell to 0.82438× in seven slots (conditional 95% interval 0.82089–0.82790×). Sao 1 MiB had one qualified slot at 0.80870×. Only one epoch qualified across all three targets, and the candidate did not advance. The pack includes all 1,626 child reports, including one pair missing its host receipt.

The revised executor reuses the Huffman reservoir. Across 144 PMU children the three-target geometric mean of old/new cycles was 1.1453× (descriptive 95% interval 1.1320–1.1614×). Median target-visit sibling activity was 100%. The old and revised versions matched through **3,324 injected read failures and retries** on the original decoder and sink, 288 exact mutation outputs and 57 Huffman marker edits. A no-read fixture verified 1,991 speculative calls across 665 geometries. All six native resource cases matched on stack high-water and recorded zero heap events.

## Raw-literal page cursor

Across 64 PMU reports, the cursor reduced Mozilla 1 MiB instructions by 1.75–1.76% at L3 and 6.45–6.49% at L19. Only **5/72 clock slots** qualified from 372 attempts and 744 child reports. One target window qualified. The throughput decision remains incomplete.

The same two clock ELF images matched through **4,275 read failures** across 15 callback geometries, including all 2,989 default read positions. In 365 observations the raw copy had already consumed literal bytes. One Mozilla L19 failure followed 54 copied literals and 323,379 published bytes. Event offsets, lengths, errors, output prefixes and resumed output all matched. The hardware guard-page suite covered 120 cases. All nine measured resource conditions had matching stack high-water marks and zero heap events.

## Offline replay

Run with Python 3 and a zstd CLI supporting `--patch-from`. The verifier runs the original analyses in temporary storage. Use `--extract-to /path/to/new-directory` to keep the reconstructed experiments under `evidence/`.

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py
```

Each experiment retains the raw samples, summaries, hashes, scripts and patches. The production deltas are `metadata-only.patch` in callback-cost, `candidate.patch` in segment-execution, `isolated-over-f48.patch` in segment-reservoir and `candidate.patch` in source-raw-cursor.

Fourteen shared files come from the committed baseline archive by SHA-256. Lossless deltas restore 30 ELF images. The verifier validates every member of the eight repacked binary or fixture archives, including the identical raw-cursor clock and contract executables. Their original container hashes are preserved as provenance. Reconstructed tar headers and compression can differ. [Shared baseline archive](../decode-literal-cap-20261222/source-sink.tar.xz)
