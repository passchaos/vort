# Choosing when to predecode a resident Zstd Huffman segment

On Dickens 64 KiB L3, decoding from the current resident Huffman segment into spare caller-page space raised ordinary callback throughput from 430.3 to 594.9 MiB/s. The same reservoir implementation reduced SAO 1 MiB L3 throughput from 336.2 to 322.1 MiB/s. A separate block-density filter on the scalar implementation protected SAO and improved the 24 fixed 64 KiB cases by 9.85%, with losses on four of those cases. Both implementations remain experimental. [Reservoir results](reservoir-rows.csv) · [Density results](dense-rows.csv)

| Implementation and fixed conditions | Conditions | Qualified pairs | Candidate / f48ce57e, 95% interval | Candidate / libzstd |
| --- | ---: | ---: | ---: | ---: |
| Reservoir, three Huffman targets | 3 | 24 | 1.10461× [1.10045, 1.10839] | 0.44545× |
| Reservoir, three controls | 3 | 24 | 1.00528× [1.00214, 1.00829] | 0.46408× |
| Density, all 64 KiB ordinary rows | 24 | 96 | 1.09850× [1.09643, 1.10096] | 0.48450× |
| Density, six 1 MiB secondary rows | 6 | 24 | 0.99292× [0.99131, 0.99469] | 0.47144× |
| Density, Dickens and Mozilla history-output controls | 2 | 8 | 0.98896× and 0.98968× | See row data |

The reservoir trial reuses the existing Huffman bit reservoir for the completely resident part of each segment, using a private reader and exact segment-end validation. The SAO 1 MiB case entered the optimized block routine 37 times and materialized 148 segments per decode. Its direct throughput ratio was 0.95789× [0.95492, 0.96113]. SAO 64 KiB improved 1.77%. Both fell below the registered 20% target.

The density trial retains the scalar segment decoder and admits blocks with at most four regenerated Huffman literals per sequence. Nineteen of 24 ordinary 64 KiB cases entered this code in the production ELF. Their paired geometric mean was 1.12460× [1.12225, 1.12690]. NCI L3 and L19 measured 0.94864× and 0.91934×, OSDB L19 0.95226× and XML L19 0.95316×. The two history-output controls and five zero-entry ordinary inputs all exceeded the 0.98× control floor. Dickens 1 MiB L19 measured 0.96619× in the secondary rows. The fixed corpus includes those losses.

All samples used the public ZstdSourceSinkDecoder.init+pump API against a retained ZSTD_DCtx_reset(session_only) and ZSTD_decompressStream. Both decoders consumed identical level 3 or 19 Silesia frames with 64 KiB input and output callback caps, single-threaded. The host was an Intel Core i7-10700K running Linux x86-64, timed on logical core 6 with observed SMT sibling 14. Vort used Zig 0.16.0 ReleaseFast, skylake+pku+sgx, at source f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8 and the indicated candidate patch. The default-assembly libzstd 1.6.0 source was 01b7154f1172432f8abe9b3bb9909e14a1176b7d. Each child alternated both decoders after warmup and checked every batch's output, guards and inputs. Per-row wire sizes, callbacks, retained workspace, release ELF and reference identities are archived.

Reservoir timing initially overlapped another project's rotating CPU benchmark. The final six-row result uses 17 slots measured after its exit and 31 replacement slots, with all earlier observations preserved. Density timing began after that external process exited. It obtained 113 of 128 physical slots in 479 attempts, then 15 in 53 additional attempts. Confidence intervals resample matched slots on this development host.

Run `sha256sum --quiet -c SHA256SUMS` and `python3 -B verify.py` here. The verifier restores the two original compressed archives byte for byte, checks both experiment manifests, evaluates per-child provenance and host qualification, and regenerates the reported row tables. The archive includes acquisition programs, actual ELF files, all measured wires and plaintexts, the reference library, separate GDB exposures, all attempted pairs and both production patches. Earlier callback cost and fault-contract evidence is in the accompanying package. [Source/sink diagnostics](../source-sink-diagnostics-20261222/README.md)
