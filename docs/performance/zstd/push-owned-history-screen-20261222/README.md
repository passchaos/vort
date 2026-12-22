# Zstd incremental owned-history ring screen

**The ring-only candidate was rejected.** On four retained-context, 4 KiB push workloads it delivered **1.68411×** the Vort baseline throughput (paired 95% interval **1.67653–1.69194×**) and **0.09916×** the matched libzstd 1.6.0 throughput. Three preregistered controls fell below the 0.98× floor. Each of the twelve conditions reached five qualified three-role visits. This decision applies to the exact four-file change from `273cc7a4f2e99630d2b5badda60684e8ca07103d` to `d9bd50d320b2b4448e56c22ffdc89f5567690cc8`. Subsequent experiments have their own executable identities and evidence. [Raw result summary](results.json) · [All throughput rows and paired intervals](rows.csv) · [Measured patch](candidate.patch.gz)

| Retained public operation | Baseline MiB/s | Ring MiB/s | libzstd MiB/s | Ring / baseline, paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| 4 KiB, Dickens 1 MiB | 74.11 | 97.41 | 1,040.71 | 1.31430× [1.30656, 1.31908] |
| 4 KiB, Dickens full | 72.31 | 95.79 | 992.17 | 1.32473× [1.30669, 1.34604] |
| 4 KiB, Ooffice 1 MiB | 45.66 | 89.96 | 904.15 | 1.97024× [1.95737, 1.98252] |
| 4 KiB, Ooffice full | 41.45 | 97.21 | 903.90 | 2.34500× [2.32897, 2.36043] |
| 64 KiB, Dickens full control | 102.20 | 99.80 | 1,004.37 | 0.97650× [0.96765, 0.98613] |
| Stable output, Dickens 1 MiB control | 94.29 | 92.35 | 1,070.24 | 0.97948× [0.96730, 0.99181] |
| Stable output, Ooffice 1 MiB control | 89.36 | 87.37 | 962.39 | 0.97774× [0.97082, 0.98492] |

## Operation and history strategies

The package-root `ZstdIncrementalFrameDecoder` resolves to `NativeIncrementalFrameDecoder`. Ordinary callers pass bounded input and output slices to `step` and call `finish` on completion. With a full default owned-history window, appending a short output slice moved most of the previous window towards the start of its allocation. An independently instrumented baseline recorded 151,943,618 bytes moved on the 10,192,446-byte complete Dickens input and 371,073,024 bytes on the 6,152,192-byte complete Ooffice input at 4 KiB. The candidate used the original allocation as a ring. Both versions still accepted compressed blocks through the normal sequence preflight and enforced the existing checksum and error-progress contracts. [Baseline public step](https://github.com/passchaos/vort/blob/273cc7a4f2e99630d2b5badda60684e8ca07103d/src/zstd.zig#L8271) · [Baseline history append](https://github.com/passchaos/vort/blob/273cc7a4f2e99630d2b5badda60684e8ca07103d/src/zstd.zig#L9456)

Facebook zstd 1.6.0 at `01b7154f` decodes complete input units directly from the offered input. Its default DStream writes into internal block/window storage and then flushes to the caller. With `ZSTD_d_stableOutBuffer`, the library requires a stable complete destination and uses its published prefix as history. The whole-frame shortcut requires the current input to contain the complete frame and enough caller output for the known content size. All six measured/control wires exceeded the largest 64 KiB input offer. [Exact source passages and hashes](references.json)

Klauspost/compress v1.21.0 at `b2f84ef9` reserves a window plus two maximum block-and-overrun spans. Its synchronous decoder writes a block into the ring and publishes the resulting slice. At wrap it retains eligible previous bytes as an external history span and excludes storage reserved for new writes. That buffer lifetime and extra storage differ from Vort's ordinary push API, which lets the caller change output storage per call. Klauspost supplied a source-level comparison. The throughput column uses Facebook libzstd. [Pinned history implementation](https://github.com/klauspost/compress/blob/b2f84ef9461aa8e944dfe8c6a9d6494a419de451/zstd/history.go#L89-L123) · [Existing upstream source archive](../reference-implementation-study-20261222/upstream/sources.json)

## Measurement and heap

All sides decoded identical upstream checksum-enabled wires in a single thread on an Intel Core i7-10700K. Full Dickens spans a 64 KiB window and 156 compressed blocks. Full Ooffice spans a 256 KiB window and 102 compressed blocks. The 1 MiB controls use prefixes of the same original members. Two additional 1 MiB frames use an 8 KiB RAW dictionary; both fail upstream validation when the dictionary is removed. The x86-64 Vort bridges used Zig 0.16.0 ReleaseFast with `skylake+pku+sgx`. The actual shared libzstd image has SHA-256 `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e` and a GCC 11.4.0 compiler comment. Its complete original compilation flags were unavailable.

Cold samples include context creation, setup, reset, decode and destruction. Warm samples prime one context and include its session reset with each decode. The ordinary and caller-bound-history modes use identical fixed input/output chunk boundaries on both sides. Stable output uses a fixed destination large enough for the frame on both sides. The original sampling phase supplied seven qualified slots. The supplement added 53 after 200 ms idle checks before each child. All 470 visits, 1,410 child reports, 6,726 timed frames, rejected visits and 5,849 supplemental idle checks are retained. Paired bootstrap intervals resample the five qualified three-role slots within each condition. [Sampling results and phase identities](results.json)

Both complete files were also decoded twice in each mode through actual allocator hooks (18 combinations). On Ooffice full/4 KiB, both Vort versions retained 393,008 decoder-owned heap bytes, comprising 262,144 bytes of owned history and 130,864 bytes of compressed storage. Initial growth issued two allocations and 16 remap requests. The public reset and second decode issued zero alloc, free, resize or remap requests. Vort's separately allocated bridge-plus-decoder context was 21,344 bytes in the baseline and 21,352 bytes in the candidate. Libzstd allocated a 95,976-byte context on creation and reached 751,400 bytes including its ordinary workspace. The repeated session issued zero additional malloc or free requests. These figures measure requested heap. Caller-owned input/output/history storage is excluded.

## Correctness, error recovery and portability

The timing harness ran 208 functional checks across the four identities (reference, baseline, ring-only, and copy-count baseline). It verified complete input consumption, whole plaintext and guards. The independent native contract suite exercised 86 scenarios and 37,086 public step calls. It checked every accepted input prefix, emitted byte, need-input/need-output transition, dictionary recovery, same-instance retry, checksum/truncation error and its byte offsets, allocator refusal, reset and deinitialization. The retained 1,740 allocator events include 29 in-place growth events. Three legacy resource-failure paths changed bytes in unpublished caller storage in both versions. Already published bytes, public progress and error outcomes matched.

Nine actual ReleaseSafe images cover the baseline, candidate and instrumented seam witness on x86-32 Linux, AArch64 Linux and wasm32-wasi. Per target, all three produced the same transcript for 1,221 scheduled public steps and nine finishes/errors. The 32-bit tests include a physically small frame that advertises an eight-GiB window. Candidate fixed decoder growth was 4 / 8 / 8 bytes respectively. The per-target requested-heap peaks matched the baseline. The observation image records genuine match reads crossing the ring boundary. All native and cross-target raw inputs, runner logs, original stored images and their SHA-256 identities can be reconstructed. [Cross-target image records](cross-storage.json)

## Verification and reuse

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py
python3 -B verify.py --replay --scratch /dev/shm
python3 -B materialize.py --group push --output /path/to/empty/push --scratch /dev/shm
```

Default verification requires Python 3.10+, Git and a zstd CLI with `--patch-from`. It restores the original clock, heap, native-contract and cross-target manifests, rebuilds the Git source-tree identities from the measured patch, recomputes the paired statistics, checks the step-level traces and checks the content of the actual nine cross-target images. The matching published upstream source archive is verified when present. `--replay` also executes the native contract bridges and all nine Linux/WASI target images. Live execution requires a Linux Skylake-compatible x86-64 host with x86-32 support, executable tmpfs, `qemu-aarch64-static` and Node's WASI preview1 runtime. The recorded cross run used QEMU 6.2.0 and Node 26.10.0. Historical compiler paths in the original receipts document the measured host.

`materialize.py` also accepts `--group contract` and `--group cross`. Use an empty output directory for each group. The `push` group reproduces the previously sealed `inputs.tar.xz` (SHA-256 `12d02310909eeeaa05575652f285a856ce9474ed5e774f1c0423e083224eddf3`), including both complete Silesia originals and six measured wires. The full-size wires provide an independent lossless representation of their original plaintext. The other four wires and closely related executable images use lossless deltas checked against their original hashes. Full unpacking needs temporary space for uncompressed libraries and traces. [Object and source checksums](SHA256SUMS)
