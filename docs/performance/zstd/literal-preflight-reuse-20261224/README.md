# Literal preflight reuse: rejected preliminary screen

On 2026-12-24, a minimal incremental Zstd candidate reused the already parsed literal section during decoded-size preflight. It removed a repeated literal-header/Huffman-tree parse, without introducing an owned-window executor, output materialization, table-plan reuse or a different history backend. The production candidate is **rejected and withdrawn**, not a supported performance improvement.

The eight-row geometric mean is **0.998044x** candidate/base (bootstrap 95% CI **[0.991373x, 1.005082x]**). The two owned/warm target rows average **1.005931x**. Neither reaches the 3% improvement bar; the confidence interval includes parity. No row is below 0.98x, but unfavorable bound/stable controls remain explicit.

| Registered case | Lifecycle/backend | Candidate/base | Base MiB/s | Candidate MiB/s | libzstd MiB/s |
|---|---|---:|---:|---:|---:|
| Dickens 1 MiB | warm owned | 1.013794x | 76.46 | 77.67 | 1096.21 |
| OpenOffice 1 MiB | warm owned | 0.998128x | 47.66 | 47.73 | 967.00 |
| Dickens 1 MiB | cold owned | 1.002979x | 76.54 | 77.20 | 1079.97 |
| Dickens 1 MiB | warm bound | 0.994130x | 96.36 | 95.27 | 1078.32 |
| OpenOffice 1 MiB | warm bound | 0.985056x | 93.76 | 91.34 | 950.82 |
| OpenOffice 1 MiB | warm stable | 0.983316x | 95.11 | 93.87 | 1008.10 |
| MR slice | warm owned | 1.001989x | 93.07 | 93.57 | 1207.04 |
| Mozilla slice | warm owned | 1.005330x | 82.41 | 83.73 | 3164.63 |

Ratios are geometric means of six paired child-median time ratios. Throughput columns separately use each role's median child median; their quotient need not equal the paired ratio. These observations do not establish current-source ranking, all-corpus parity or industry leadership.

## Isolation limitation and decision

This is a **preliminary development screen**. No concurrent test compiler was observed at the start of the 75.28-second acquisition. The parent subsequently required a compilation-completion barrier for its check/WebAssembly validation, but that dependency arrived after the screen had finished. Absence of parent compilation **throughout the whole epoch was not independently proved**. CPU/SMT and per-child timing checks below do not prove physical isolation or exclude contention on other cores and shared resources.

The parent explicitly chose to withdraw this neutral parse-only candidate and **not** spend additional time repeating it after the barrier. Do not treat these samples as a dedicated-host merge gate. The negative outcome is sufficient to avoid claiming a win; it is not a precise proof of a production slowdown.

## Source, fixtures and APIs

The baseline was freshly rebuilt from HEAD `1c2181584becc5f70392dd0e9d9a0b2dc92e19a5`. The candidate was freshly rebuilt from a frozen dirty workspace snapshot, not from a historical experiment library. Both use Zig 0.16.0 `ReleaseFast`, `-mcpu=skylake+pku+sgx`, identical public-API bridge and C timing harness, and freshly built per-role Huffman objects. `identity.json` records the exact ELF identities and commands:

- baseline SHA-256: `a1b3f2c35726bad6ff3ddc47f33ba6a019846eb0cfb722510a21b1d48600dff5`
- candidate SHA-256: `a5afabc23d94dd805767db0c2a836cb7c2890f7d0b25b6f19373e5d7885689fb`

`candidate.patch.gz` (losslessly compressed) contains the exact frozen production candidate and regression tests relative to that HEAD. Tests were being added during preparation, so the initial pre-copy patch did not initially match the snapshot. Before timing, the producer verified every frozen candidate source file against current source and rebound the patch/identity. `identity.json` discloses this correction. The actual build source manifest and full source/binary snapshots remain in the local acquisition directory, not in this small package.

The host is Linux x86-64, Intel Core i7-10700K; single decoder-thread children run on CPU 7, SMT sibling 15, coordinator CPU 0. `fixtures.json` binds checksummed Silesia raw/wire hashes, offsets, compressed sizes, levels and windows. All rows decode the same wire within an A/B/reference triplet. Offers are 4/4 KiB except MR (4/8 KiB), Mozilla (16/4 KiB), and stable output (one fixed 1 MiB destination).

Vort calls `NativeIncrementalFrameDecoder.step` or `stepStable`; libzstd calls `ZSTD_decompressStream` with stableOutBuffer for stable rows. Warm construction and priming are outside timing, while reset and complete step/finish are inside. Cold creation/destruction are included. Bound history uses caller-owned storage and remains a separate lifecycle.

The reference is libzstd 1.6.0, upstream `01b7154f1172432f8abe9b3bb9909e14a1176b7d`, ELF SHA `c76f4c4457df67a5e0c7bb6bb4f58b9857cf4f2cdd7925bfb9345daac4e6b83e`. An initial loader probe detected and rejected accidental system-library resolution before the screen. The producer then supplied a private hash-identical reference copy and SONAME symlink. Every actual child verified the loaded reference path and hash.

## Raw observations and resource scope

`plan.json` registers eight rows, six role-order permutations, seven complete frames per child, and quality criteria. The compressed ledger retains **all 59 attempts**: 48 qualified triplets, 1,008 measured frames and 11 rejected attempts. The immediate 200 ms CPU/SMT precheck requires both <=1% busy; children require minimum thread CPU/wall ratio >=0.95 and batch max/min wall time <=1.2. All rejected attempts remain available rather than being silently removed.

Every actual decode checks full plaintext, input immutability, input/output/history guards, consumed/written totals and successful completion outside the timing interval. This is **not** a per-public-step equivalence observer. Recorded requested live/peak working bytes match exactly between A/B on every row, as does 21,344-byte fixed state. These are not RSS, foreign-library peak heap, allocation-event, stack or executable-size measurements. Separate correctness/test receipts are maintained by the parent; this package does not substitute for them.

## Offline verification and native reproduction

This small committed package contains observations, identities and the candidate patch, **not** the large decoder libraries or complete source/input archives. With Python 3.9+ and no compiler, Git checkout, corpus, native library or executable scratch space required:

```sh
sha256sum --quiet -c SHA256SUMS
python3 -B verify.py
```

The offline verifier independently reads compressed raw data, validates recorded role/image/fixture identities and quality criteria, recomputes all eight paired ratios, reference ratios, throughput and resource summaries, and recomputes the 10,000-draw seeded bootstrap CI. Bootstrap resamples six visits **within each fixed row**, equally weighting the registered rows; it does not represent a broader corpus population. Offline success proves arithmetic and receipt consistency, not binary execution or physical isolation.

Native reacquisition requires the local producer directory `docs/performance/data/zstd-literal-preflight-reuse-20261224`, its scripts/frozen inputs or original fixture dependencies, Zig at its recorded path, cc, pinned libzstd and compatible Linux x86-64 hardware. The local producer has `prepare.py`, `screen.py`, `verify.py`, actual source trees/images and all original inputs. It must be copied before reacquisition to preserve the epoch; its screen command overwrites its own raw ledger. Do not use the current production source after candidate withdrawal as if it were the frozen candidate.

## Final production disposition and correctness receipts

The parent independently recomputed every row and both geometric means from the
raw ledger and ran the offline verifier. `src/zstd.zig` was then restored to HEAD;
no parse-only production optimization remains. The final change adds a regression
in `src/zstd/incremental/decoder_tests.zig` for regenerated-block quota rejection
before output, unchanged guarded bytes, and decoder reset across three chunk
sizes. Internal block streaming maps to `direct_output` in public diagnostics;
the test preserves that existing contract.

`validation.json` and compressed test logs separate candidate validation from
final-source validation:

- Candidate default block-stream tests: **36/36 passed**.
- Candidate incremental, history/compressed-workspace and stable-output suite:
  **669/669 passed**, **34/34 build steps succeeded**. Public-consumer modules in
  that suite use their build-defined ReleaseFast mode; the invocation requests
  ReleaseSafe for the codec tests.
- Final source after production withdrawal: default block-stream tests **36/36
  passed** and decode-memory contracts **45/45 passed**, both requested ReleaseSafe.
- The combined `check`/memory/WebAssembly attempt **did not complete**: it hit a
  600-second timeout, and WebAssembly runners also failed because the system
  Node v12.22.9 cannot load `node:fs`. It is not a passing broader or cross-ISA
  validation. No full repository test gate is claimed for this iteration.

Next optimization work should address complete push sequence execution/materialization and duplicated per-sequence work rather than merging this isolated literal-parse change.
