# Decoding small Zstd members without a content-size field

## Integrated production-source comparison

Commit `006bf8777640bf56691a16f9e439c8fc96315688` on source tree `5a04d9de2b9c8ec25ae4f79762ad32b95275d8e0` combines exact-sized sole blocks, four-stream counting, an inline eligibility check and strict substream boundaries. The baseline was `53f1af5abe40a480f7329125a2204cc43d8e317f`. Both public allocating decoders and the pinned default-assembly libzstd 1.6.0 comparison allocate and release their output in the timed operation. The same 30-condition manifest, single-thread policy, CPU/SMT pair, input hashes and admission thresholds described below apply to this comparison.

Four unknown-size 64 KiB-per-member targets measured **1.84598× baseline** (paired 95% interval **1.84430–1.84794×**). All 26 control rows reached at least **0.98976×**. The 256-byte unknown-size control reached **0.99237×**. All 30 heap traces were identical. The measured stack change ranged from 16 bytes less to 160 bytes more, with the increases occurring on unknown-size rows. The stack measurement uses two fills of a guarded 4 MiB pthread stack in a separate process per role and wire. The 240 qualified windows came from 401 attempts on the shared host.

| Concatenated Silesia prefixes | Level | Wire bytes | Vort MiB/s | libzstd MiB/s | Vort / baseline | Vort / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mozilla / Dickens | 3 | 43,047 | 598.8 | 1,303.6 | 2.10955× | 0.45825× |
| Mozilla / Dickens | 19 | 38,247 | 402.9 | 1,070.6 | 1.55478× | 0.37647× |
| Samba / XML | 3 | 29,362 | 823.8 | 1,787.3 | 1.99120× | 0.46159× |
| Samba / XML | 19 | 25,676 | 828.2 | 1,746.3 | 1.77800× | 0.47333× |

The scalar reader now consumes one complete symbol inside its declared substream and checks its expected regenerated count and bit end before transitioning. All 563 valid boundary inputs and all 76 malformed inputs produced their expected results, including rejection of the 13 previously accepted malformed inputs. They account for 130 allocation-failure observations in which the corrected decoder reports corruption before allocating. The other 5,838 boundary observations matched the baseline. The integrated source passed 432 full-byte Silesia cases, 1,792 upstream valid inputs and 1,168 existing stream error/allocation observations. The same source passed 128 native ReleaseSafe Huffman tests. Native 32-bit x86, emulated AArch64 and Node WASI each ran 19 selected tests successfully. Seven named contracts and twelve imported-module tests were included in each executable.

An earlier production layout at `06096c2a` measured 1.80531× on the four targets but fell to 0.95524× on the unknown-size 256-byte control. Its second member has 230 single-stream Huffman literals. Inlining the eligibility check keeps that member out of the grouped-count function. The independent single-variable screen and the full rejected matrix are archived. The final comparison above includes the strict boundary changes and the revised call site together.

The current-source archive contains the raw 30-row matrix, resource results, timed binary hashes, exact binaries and build drivers. The current-contracts and current-cross archives contain actual execution receipts, original observations, full fixtures or generators and recorded executable identities. `production.patch.gz` reconstructs the tested source from the baseline for replays after a Git rebase.

## Incremental experiment measurements

Two successive experiments reduced the cost of the allocating API on concatenated 64 KiB members. Measurements use single-threaded Zig 0.16.0 ReleaseFast on Intel Core i7-10700K, Linux x86-64, skylake+pku+sgx, and pinned default-assembly libzstd 1.6.0. Both roles allocate and release their output inside each call. The four target rows pair Mozilla with Dickens and Samba with XML at compression levels 3 and 19. The two members each have a single compressed block. The control set covers known-size inputs, large frames, single members and smaller payloads.

| Measured change | Baseline for this experiment | Four target rows, baseline-relative geomean | Paired 95% interval | Lowest of 26 controls |
| --- | --- | ---: | ---: | ---: |
| Execute a sole member block into the exact space obtained by ordinary sizing | Production source 53f1af5a | 1.23913× | 1.23719–1.24102× | 0.98985× |
| Validate four Huffman streams in groups of five codes using the complete table | Sole-block experiment | 1.42653× | 1.42023–1.43183× | 0.98739× |

The second comparison independently filled 240 paired windows in 353 attempts on CPU 6 and its SMT sibling 14. Its candidate reached 395–799 MiB/s on the four targets, or 0.370–0.456× the reference. Each process retained the same input and checked the complete output. All 30 isolated glibc allocation traces and painted-stack peaks matched its immediate baseline. In the first experiment the two measured primary small-target stack watermarks increased by 176 bytes. The archives retain the changes to the measured source, actual clocks, per-role binary identities, input hashes, command lines, allocator observations and stack scopes.

## Validation

The integrated full ReleaseSafe verification completed with Build Summary: 573/573 steps succeeded; 6563/6565 tests passed (2 skipped). The executed root test binary had SHA-256 06287c3442cc42fcb0084985cc7e20a59cadf33450eac622c05241ed2e5d8516. Both Zig caches started empty. The source tree, execution command, six regression names, actual binary identity and full verbose log are in verification.json and release-gate.log.gz.

The sole-block experiment matched the production baseline in 432 Silesia byte comparisons, 1,792 upstream-generated inputs and 2,330 paired allocation and failure observations. The two separately injected fallbacks restored the same public outcomes. Each of the native 32-bit x86, emulated AArch64 and WASI ReleaseSafe binaries passed all 16 selected tests, including four full real two-member outputs.

The four-stream experiment matched its scalar baseline on 639 inputs and 5,968 paired allocation observations. All 563 valid inputs produced the expected bytes, including states with an empty fourth segment. On the other 76 inputs both versions accepted 13 cases with invalid stream boundaries. All 13 were already accepted at a0bdcce1 and 53f1af5a. The pinned 1.6.0 decoder and the system 1.4.8 decoder disagreed on 60 malformed cases. The per-version size and allocation outputs are in the count-contracts archive.

## Replay

Run `sha256sum -c SHA256SUMS` and `python3 -B verify.py` here to check the stored files, per-process admissions, paired statistics, cross-target receipts, public error contracts and measured library identities. Each archive contains the collection drivers and its own manifest. The companion reserved-block package contains the primary, held-out and small fixture generators and the matched allocator reference lifecycle. Its Silesia and libzstd identities apply to these experiments.
