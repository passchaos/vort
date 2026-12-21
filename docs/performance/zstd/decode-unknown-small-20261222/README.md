# Decoding small Zstd members without a content-size field

Two successive experiments reduced the cost of the allocating API on concatenated 64 KiB members. Measurements use single-threaded Zig 0.16.0 ReleaseFast on Intel Core i7-10700K, Linux x86-64, skylake+pku+sgx, and pinned default-assembly libzstd 1.6.0. Both roles allocate and release their output inside each call. The four target rows pair Mozilla with Dickens and Samba with XML at compression levels 3 and 19. The two members each have a single compressed block. The control set covers known-size inputs, large frames, single members and smaller payloads.

| Measured change | Baseline for this experiment | Four target rows, baseline-relative geomean | Paired 95% interval | Lowest of 26 controls |
| --- | --- | ---: | ---: | ---: |
| Execute a sole member block into the exact space obtained by ordinary sizing | Production source 53f1af5a | 1.23913× | 1.23719–1.24102× | 0.98985× |
| Validate four Huffman streams in groups of five codes using the complete table | Sole-block experiment | 1.42653× | 1.42023–1.43183× | 0.98739× |

The second comparison independently filled 240 paired windows in 353 attempts on CPU 6 and its SMT sibling 14. Its candidate reached 395–799 MiB/s on the four targets, or 0.370–0.456× the reference. Each process retained the same input and checked the complete output. All 30 isolated glibc allocation traces and painted-stack peaks matched its immediate baseline. In the first experiment the two measured primary small-target stack watermarks increased by 176 bytes. The archives retain the changes to the measured source, actual clocks, per-role binary identities, input hashes, command lines, allocator observations and stack scopes.

## Validation

The sole-block experiment matched the production baseline in 432 Silesia byte comparisons, 1,792 upstream-generated inputs and 2,330 paired allocation and failure observations. The two separately injected fallbacks restored the same public outcomes. Each of the native 32-bit x86, emulated AArch64 and WASI ReleaseSafe binaries passed all 16 selected tests, including four full real two-member outputs.

The four-stream experiment matched its scalar baseline on 639 inputs and 5,968 paired allocation observations. All 563 valid inputs produced the expected bytes, including states with an empty fourth segment. On the other 76 inputs both versions accepted 13 cases with invalid stream boundaries. All 13 were already accepted at a0bdcce1 and 53f1af5a. The pinned 1.6.0 decoder and the system 1.4.8 decoder disagreed on 60 malformed cases. The per-version size and allocation outputs are in the count-contracts archive.

## Replay

Run `sha256sum -c SHA256SUMS` and `python3 -B verify.py` here to check the stored files, per-process admissions, paired statistics, cross-target receipts, public error contracts and measured library identities. Each archive contains the collection drivers and its own manifest. The companion reserved-block package contains the primary, held-out and small fixture generators and the matched allocator reference lifecycle. Its Silesia and libzstd identities apply to these experiments.
