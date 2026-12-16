# Current Medium / active-table public evidence

The active candidate builds with 11/11 steps and passes all 144 live public conditions. The Medium control reuses the exact existing `104c4858...` image; its 144 original raw receipts are replayed, with no control probe execution or rebuild. All 288 reports and the actual process terminal receipts are retained.

The complete 3,322-file frozen Medium control inventory exactly matches its original build inventory. The active candidate contains 3,325 files and the exact seven-file delta. All 18 Vail source/build inputs match the Medium build. Source, Vail, the two ELF images, the original 72 fixture identities, and live payload hashes are checked before and after public validation.

Both public API lifecycles use one codec thread, caller-owned guarded output, iterations=1, warmup=0 and rounds=2 on CPU0. The probes are Zig 0.16.0 ReleaseFast x86_64-linux-gnu skylake+pku+sgx. The reference is pinned default-ASM libzstd 1.6.0. Every report validates decoded bytes and counts, destination guards, unchanged input and the actual loaded reference.

The candidate keeps the existing 36/36 GREEN contracts. Source prepare/resolve and the other documented value-copy gaps remain outside this slice. Generic retention consistency is recorded separately in `source/generic-flag-only.patch`.

`matched-evidence.json`, `plan.json`, `source-control-proof.json`, before/after identity records and `source/` bind the exact source delta to the two ELF images. `build-terminal.json` and `public-terminal.json` record actual completed process return codes.

The recorded prototype performed no timing or full build gate and made no
production commit or push. These artifacts are ready for a later matched
whole-operation comparison. Its Medium base was subsequently rejected by the
[expanded current-source matrix](../zstd-medium-adoption-20261216/README.md);
correctness of this separate table change does not establish production
eligibility. A successful pilot would still require comparison after rebasing
the table change alone to the current main source.

Offline replay from an extracted archive:

```sh
sha256sum -c MEMBER_SHA256SUMS
python3 -B offline/replay.py
```

Offline replay validates all raw receipts, actual terminal hashes, source inventories and archived ELF hashes without executing codecs.

Repository-package replay checks the archive SHA256, all 345 indexed files
and the checksum index (346 total members), then invokes that same offline
replay in a fresh directory:

```sh
sha256sum -c SHA256SUMS
python3 -B verify.py
```

No timing samples or performance decisions are contained in this package.
