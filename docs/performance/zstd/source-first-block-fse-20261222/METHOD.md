# Source and sink timing and replay

## Measured operation

Each single-threaded x86-64 Linux child called the public `ZstdSourceSinkDecoder.init+pump` with caller-retained workspaces. Its matched competitor reset its retained `ZSTD_DCtx` with `ZSTD_reset_session_only` and used `ZSTD_decompressStream`. The probes verified every batch's output, buffer guards, logical counts, compressed input identity, library mapping and executable identity. Raw child JSON records source and sink callback traffic separately for Vort and libzstd.

The reference was upstream libzstd 1.6.0 at revision `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC 11.4.0, default assembler enabled, `-O3 -DNDEBUG -march=skylake`. Its shared object SHA-256 was `8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`. Vort was built with Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`. Measurements ran on an Intel Core i7-10700K development host, pinned to logical CPU 6 with CPU 14 as its SMT sibling. Turbo was enabled. Each archived inputs file preserves the environment, complete configurations and exact files.

## Qualification and estimates

The primary epoch preregistered 24 original 64 KiB staging conditions, six original 1 MiB staging conditions, two history-as-output controls and 48 disjoint-offset conditions. Each 72-condition extension covers the same twelve Silesia files, two compression levels and three size/cap combinations. Whole files and 1 MiB prefixes use 64 KiB read and write caps. The 64 KiB prefixes use 4 KiB caps. Long-batch confirmation selects weak conditions and fixed controls under its own registered plan.

Each adjacent observation pairs the baseline and candidate child. Within each child, Vort and libzstd alternate execution order. Both children must satisfy CPU time divided by elapsed time of at least 0.95, sibling busy ticks at most 1%, and maximum divided by minimum batch duration at most 1.20 for each implementation. Both roles must pass and the foreign-worker exclusion must clear. Only the first qualified pair fills a slot. Rejected attempts, host waits, individual child reports and makeup phases remain available under the original phase directories. The replay checks exact reports, the recording ledger, row and role order, source identity, input identity, the physical criteria and the complete absence of missing slots.

The direct speed ratio divides baseline Vort nanoseconds by candidate Vort nanoseconds within a qualified slot. Each side uses the median of its per-decode times across measured batches. For each group, the original analyzer aggregates rows within each slot epoch, then resamples those epoch ratios with replacement 4,000 times under seed 12222026. Its lower and upper columns use the 101st and 3,900th ordered draws. Individual rows use the same resampling routine across their slots. The candidate/reference field is the geometric mean of libzstd nanoseconds divided by candidate nanoseconds from paired batches.

`throughput.csv` also reports decoded MiB/s for baseline, candidate and each child's matched reference. Each value uses median batch duration within a child and the geometric mean across qualified slots. Its retained bytes sum decoder/context, pages and workspace fields reported by that child. These figures cover caller-retained working memory. Process RSS, original input, destination storage and the operating system's buffers are outside this scope. The individual component sizes and per-side callback byte counts remain in each raw child report.

## Source, blocks and retries

The timed baseline was `f48ce57ea4dc59a4d22bde23fb50b1183c8e4dc8`. The initial FSE candidate used LL and ML slot frequencies to estimate the fraction of short pairs. The corrected candidate adds `initial_frame_decoded == 0` to the admission tests. Empty preceding blocks preserve eligibility, and each concatenated member starts with a fresh frame count. A nonempty dictionary, unsupported callback capabilities or insufficient page space keep their corresponding fallback behavior. The production ELF identity is in `candidate-identity.json`.

The native contract archive retains all 87 public observations, their raw debugger reports, f48 reference observations, page controls and the original retry streams. Of 251 ordinary compressed blocks, 103 satisfied the earlier table criterion. Comparing the two actual entry traces shows that the new kernel admitted 46 and removed 57. Nine capability/history controls have zero entries. In Dickens 1 MiB L19 the first block produced 16,363 bytes and had 2,188 local matches, including 2,002 paired short copies. The following ten blocks had 111,524 matches and 47,296 of their starting positions referred to earlier frame history. The eleven blocks published 1,048,576 bytes through 19 sink writes. `per-block.csv` gives local and prior-history counts, read calls and write calls from the instrumented predecessor. Corrected public-path traces preserve all writes. Fault replay checks every injected ordinal, its same-decoder resume and the subsequent complete output for 3,324 reads.

The cross archive contains original x86-32, AArch64/QEMU and wasm32-wasi/Node run receipts. The source and instrumented images passed 20 tests each and each recorded 35 multi-block observations across single, concatenated and empty-prefix frames. Recorded reruns used the frozen runtimes. The default offline verifier recomputes the baseline and corrected Git source trees, validates six complete images and their separate linked objects, checks the three optional archive identities and compares the recorded replay transcripts. Optional flags materialize the baseline source archive and the original compiler and runtime archives for independent byte and member checks.

## Offline verification

Place this directory alongside the three published siblings `source-segment-fse-20261222`, `source-segment-prefix-20261222` and `source-segment-admission-20261222`. Their original staging names are also accepted. Originals are restored into a private directory. All input and executable references used by the verifier are local. Original experiment commands contain their historical absolute paths.

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py --dependencies .. --extract-to /tmp/vort-first-block-replay
```

The retained directory has `previous/` for the verified predecessor, and `evidence/zstd-stream-.../` for the corrected candidate and the previous 72-condition extension. Inside each clock directory, `completed-phases.json` identifies all phases and gives the exact original CSV and summary hashes. The archive requires Python 3, Git, zstd and gzip.

The optional source and runtime arguments are `--repo PATH_TO_VORT` and `--tools PATH_TO_FROZEN_ARCHIVES`. To rerun the six restored executable images, place the predecessor's `zstd-stream-fse-cross-20261222` directory beside the corrected cross directory, then run `sh replay-images.sh` there with the frozen runtime archives available. The replay command emits a fresh transcript to standard output and standard error.

The original Silesia download URL and ZIP identity, twelve original members, 36 plaintext identities and 72 generated frame identities are in `corpus.json`. Each full file is identified by its byte length and SHA-256. Original plaintext files and the large compressed corpus are supplied by the verifier's caller. On this host all 72 frames were reproduced byte-for-byte from twelve separately verified originals using the pinned libzstd. To repeat using local files, pass the two restored extension inputs ledgers to `corpus.py --inputs OLD_INPUTS NEW_INPUTS` and add `--corpus FILE_DIRECTORY --lib LIBZSTD_PATH`. Optional `--archive ZIP --frozen FROZEN_ROOT` additionally checks the original ZIP and all frozen fixture bytes.
