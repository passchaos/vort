# Single-span Zstd history copy on the ordinary source-to-sink path

**Rejected at the registered 3% threshold.** The three target conditions reached **1.01745×** baseline throughput, with a paired 95% interval of **1.00708–1.03016×**. Their reference-normalized ratio was 1.00810× [1.00010, 1.01480]. All seven controls cleared the 0.98× floor. The lowest control was Sao 64 KiB L3 at 0.99690×. The measured candidate averaged 0.54975× the throughput of retained libzstd 1.6.0 on the three target rows. [All ten results and throughput in MiB/s](rows.csv)

| Target | Candidate / baseline [95% interval] | Reference-normalized | History calls per decode | Calls crossing the physical ring end |
|---|---:|---:|---:|---:|
| Dickens 1 MiB L19 | 1.01368× [1.00129, 1.02477] | 1.01333× | 47,296 | 0 |
| Dickens full L19 | 1.03194× [1.00567, 1.07047] | 0.99725× | 610,362 | 1 |
| Reymont full L3 | 1.00690× [0.99732, 1.01628] | 1.01380× | 289,780 | 0 |

## Work eliminated and measured

After validating the requested distance and length, `Binding.copyBack` can issue one exact copy when the requested history bytes occupy a single contiguous span. A wrapping request retains both copies. The baseline contains the first-block correction at `ef95dd5b7703d336fb29acec20d7b7208927bcf3`; only `src/zstd/decode/history_workspace.zig` changes from that revision. [Delta against the measured baseline](single-span.patch.gz) · [Complete candidate against f48ce57e](candidate-f48.patch.gz)

Hardware execution breakpoints on the ordinary release ELFs confirm the counts above. On Dickens 1 MiB the changed copy and guard interval saves 993,216 instructions per decode; other code executes about 393,806 additional instructions, leaving a 599,410-instruction reduction across the public call (2.55%). On the full Dickens input, the interval saves 12,817,581 instructions and other code adds about 3,180,439, for a net reduction of 9,637,142 (4.83%). The memcpy implementation itself has identical bytes in both ELFs. Two controls produce those same respective plaintexts from 16 or 156 independent single-block frames. Both have zero history-copy hits, yet their instruction counts fall by 2.75% and 2.73%. Code generation outside the changed interval therefore contributes to the executable-level differences. The separate CPU 2 instruction campaign used 44 interleaved processes. The physical-clock observations above include all execution costs. [Instruction attribution](instructions.csv)

## Sampling

The public API was ZstdSourceSinkDecoder.init+pump, with ordinary source reads, staged sink output and 64 KiB callback caps. Both probes alternated Vort with a retained libzstd 1.6.0 ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream on the same wire and plaintext. Each fresh child validated full plaintext, unchanged wire, guards and logical progress. The retained memory scope covers the Vort decoder and caller workspace, and the reference context and two pages. The executables used Zig 0.16.0 ReleaseFast, x86_64-linux-gnu, skylake+pku+sgx; the pinned upstream revision 01b7154f1172432f8abe9b3bb9909e14a1176b7d used GCC 11.4.0 with -O3 -DNDEBUG -march=skylake -fPIC and upstream assembly enabled.

The source prerequisite receipt was observed on 2026-12-22 at 14:42:06 Asia/Shanghai, before acquisition of the shared lock for CPU 6 on the i7-10700K. The initial phase and two make-ups all used lock inode 15993754. A logged 100 ms idle check on sibling CPU 14 preceded each actual pair. **1,721 idle preflight misses launched no pair.** Each measured child then required CPU/wall ≥0.95, sibling busy ≤1% and six-batch max/min ≤1.20 independently for Vort and the reference. The coordinator checked for competing matched.py processes before, during and after work. No measured pair recorded a foreign coordinator. The four BC and four CB slots in each condition retained their first qualified pair. Two warmup and six measured batches per child used 128, 24 or four decodes per side for 64 KiB, 1 MiB or full inputs.

The three phases admitted 77/80, 0/3 and 3/3 remaining slots in 419, 36 and 17 attempts respectively. The archive preserves **472 attempted pairs, 944 child reports, 392 unqualified pairs, all preflight observations and all lock receipts**. Across children, 618 missed the sibling guard, six missed CPU/wall and 177 missed the spread guard. Reasons overlap. The interval uses 10,000 seeded paired-epoch resamples of the fixed three target rows. This is a ten-condition, one-host pilot.

## Offline verification

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
python3 -B verify.py --silesia /path/to/silesia.zip
```

Default verification restores the exact ordinary ELFs by reversible deltas against the adjacent source-segment-admission-20261222 package, recomputes every physical and PMU result and verifies seven available wires byte for byte. The baseline and candidate ELF SHA-256 values are `765b4bc45f6d879372188a80a39387d952d442c8a5b868b8d79d494bc8a397f2` and `6ea1dce1e7331caec86e8f719839bf9a14b307662a62ea09927f4b56097590b7`. The small production delta decompresses to SHA-256 `07f7f4984653d55338f02c56718f8f9b77f4fb2dea73b88c95063a7903df687d`. [Verifier](verify.py) · [Shared reference and anchor images](../source-segment-admission-20261222/README.md)

The optional Silesia argument accepts the original ZIP (SHA-256 `0626e25f45c0ffb5dc801f13b7c82a3b75743ba07e3a71835a41e3d9f63c77af`) or a directory containing the hash-bound Dickens and Reymont full source files, named as corpus members or registry *.full.plain files. This additionally regenerates the full Dickens L19 wire, full Reymont L3 wire and the 156-member full Dickens control. That replay verifies all ten wires, every byte of all 172 independent members, both original acquisition manifests and the original benchmark verifier. Use --extract-to with a new directory to retain the restored subreports. The original raw CSV within the PMU evidence retains its historical digest; the top-level CSV tables use LF.
