# Source decoding selected by prepared FSE slot counts

**The two primary throughput groups passed. Dickens 1 MiB L19 failed the independent 0.98× floor.** The frozen candidate is patch `513226c086f8eeebcfe90b098d1d73a3a5bbb448a413cda796700fa773e04027` on `f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8`. The exact candidate clock probe is `dff686b3e57af936616007df0ee5ff0c2102499e581f72bb4bb8b4276a88837e`. [Candidate patch](candidate.patch.gz) · [Source and ELF identities](candidate-identity.json)

## Matched clock

All **320/320 slots** covered 80 conditions against the same Vort baseline. The first phase filled 311 slots in 1,229 adjacent process-pair attempts. The second filled the nine outstanding slots in 25 attempts. Both phases together retained 2,508 raw process reports and 934 rejected pairs. Every qualified pair used the public retained-workspace source/sink lifecycle and preserved the complete decoded bytes, callbacks and input guards.

| Fixed conditions | Rows | Slots | Candidate/baseline (paired 95% interval) | Reference-normalized candidate/baseline | Candidate/libzstd |
|---|---:|---:|---:|---:|---:|
| Original 64 KiB, staged | 24 | 96 | 1.17847× [1.17747, 1.17948] | 1.18413× | 0.52248× |
| Silesia slices at offset 2 MiB, staged | 48 | 192 | 1.11765× [1.11506, 1.12020] | 1.11643× | 0.50310× |
| Original 1 MiB, staged | 6 | 24 | 1.01835× [1.01097, 1.02546] | 1.01660× | 0.47724× |
| History-output controls | 2 | 8 | 1.01450× [1.00752, 1.02153] | 1.00686× | 0.42466× |

The registered bar was at least 1.03× with the lower interval above parity on both the first and second groups. Dickens 64 KiB L3 reached 1.38807× [1.37962, 1.39538] against a 1.20× target. The individual history controls reached 1.01641× and 1.01260×. All 80 row results include compressed and plaintext byte counts. [Primary rows](rows.csv)

## Independent long batches

Two initial ratios were below 0.98×. The confirmation compared the same binaries over six independent adjacent pairs per condition with 16 MiB of output per timed batch. It filled **60/60** slots on the two flagged rows and eight preselected anchors. The two phases retained all 299 pair attempts and 598 process reports.

| Flagged row | Primary direct | Long direct (paired 95% interval) | Long reference-normalized |
|---|---:|---:|---:|
| Dickens 1 MiB L19 | 0.97539× | **0.96971× [0.96578, 0.97390]** | 0.96214× |
| Mozilla 32 KiB L3 at offset 2 MiB | 0.97682× | 1.01359× [0.98672, 1.04297] | 1.03079× |

All eight fixed anchors cleared 0.98× and Dickens 64 KiB L3 retained 1.38387×. The Dickens 1 MiB L19 confirmation fails the registered row-level requirement. This package records the 80-condition screen and its own confirmation. The separate 72-condition expansion has its own evidence and decision. [Long-batch rows](confirmation-rows.csv)

## Selection and contracts

The public Vort operation is `ZstdSourceSinkDecoder.init+pump` on retained workspaces, with 64 KiB callback caps. The reference uses a retained DCtx with session-only reset and `ZSTD_decompressStream`. The ordinary candidate uses staged output, a resident WholePage sequence stream, Huffman literals and no dictionary history. Each prepared literal-length and match-length slot qualifies as short when its largest possible length is at most 16. The selector first requires at least as many sequences as the sum of the two table sizes. It then requires the Fréchet lower bound on their joint short probability to be at least 52/64. Prediction scans the prepared tables and performs no source reads. Exact copy, history, bit-end, spare-page and output bounds still apply during execution.

The independent parser verified the compressed FSE counts against pinned libzstd and replayed the model on **78 unique wires**. Actual selection on the uninstrumented ReleaseFast ELF matched the predicted offsets for **103 of 251 compressed blocks** across 47 wires, with 412 admitted suffixes per ordinary traversal. Nine history, resident and block-read controls had zero selected blocks. On Dickens the complete 17,749-byte sequence payload fit. A 6,021-byte literal page missed the required spare space by one byte, and a 6,022-byte page admitted the segment. Both decoded identical plaintext. All 87 ordinary/control cases retained the same callback counts and bytes and the same workspace fields as baseline. Ordinary Vort retained 281,280 bytes for Dickens 64 KiB and 1,329,856 bytes for Mozilla 1 MiB. Every one of 3,324 source-read failures recovered to the full original output on the same decoder and sink, with identical ordered read/write traces and published prefixes. ReleaseSafe ran 24 focused tests and 94 source API test entries.

The source and diagnostic images each ran **18/18** on native 32-bit x86, AArch64 Linux under QEMU, and wasm32-wasi under Node. All six exercised 7,500 slot-count/amortization boundary decisions. Source and diagnostic runs checked complete 65,536-byte Sao outputs for matching L3/L19 inputs, a 127-byte literal page, callback failure/retry and guards. The diagnostic builds observed one actual L19 block, four suffixes and 6,603 bounded paired copies. L3 declined the FSE model. The tiny-page L19 control passed the model and declined the kernel. [Cross-target receipts](cross-targets.json)

## Offline replay

Use Python 3, zstd with `--patch-from`, GNU gzip, Git, and nm on x86-64 Linux. The model cross-check calls the normalized-count parser in the restored, SHA-pinned libzstd 1.6.0 default-assembly shared library (upstream `01b7154f`). It does not time decoding or rebuild images. The two sibling archives supply the 78 frozen wires, corresponding plaintexts, baseline/library images and byte-identical retry logs. [Original frozen handoff](../source-segment-admission-20261222/README.md) · [Offset fixtures and retry traces](../source-segment-prefix-20261222/README.md)

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py
```

Use `--dependencies DIR` if the two sibling packages are elsewhere, or `--extract-to NEW_DIR` to keep the reconstructed files. The default verifier checks the full source tree identity from its Git object listing, verifies the changed blobs against their preimages, applies the exact production patch in temporary storage, and checks the separately instrumented files. It validates every frozen cross-target image, linked object and original run receipt. For byte-exact recovery of the original full source tar, supply `--repo PATH` pointing to a repository containing f48ce57e. The optional `--tools DIR` verifies the frozen Zig 0.16.0 distribution and QEMU/Node runtime bundle from the cross experiment's `tools/` directory. Their exact distribution and runtime hashes are recorded in toolchain.json and the original cross manifest. This compact bundle omits those two tool archives, totaling 94 MiB. All six execution receipts were independently replayed with the archived runtimes by the cross-test producer. The nine linked-object/image payloads are included here. The initial candidate ELF that lacked the ordinary-source capability check is identified separately from the final timed ELF.

The handoff contains the main and confirmation plans, all attempted pairs and public child reports, phase receipts, the complete slot model, original/diagnostic source changes and cross-target execution logs. Clock children used one codec thread, CPU 6 with SMT sibling 14, Intel Core i7-10700K, Zig 0.16.0 ReleaseFast and `skylake+pku+sgx`. Qualification required child CPU/wall at least 0.95, sibling busy at most 1%, batch spread at most 1.20 per side and clear registered process-isolation checks. Intervals resample the paired epochs of the fixed cohort.
