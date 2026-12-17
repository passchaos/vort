# Prepared linear queries: accepted candidate, 2026-12-17

Decision: **ACCEPT_CANDIDATE; FULL_GATE_COMPLETED**. The canonical
[gate-state.json](gate-state.json) records new session **44553**, launch chunk
`5f4cb9`, terminal chunk `b18ceb`, and exit 0. The original
[closed-tool result](gate-terminal/full-gate-terminal-tool-receipt.json) has no
session field; the original
[final verification](gate-terminal/full-gate-final-verification.json) binds
session, source, and [Root original gzip](gate-terminal/vort-full-gate.log.gz).
The frozen summary is **573/573 steps succeeded; 6547/6549 tests passed
(2 skipped)**. The sole gate owner is `root`. Its original
[launch identity](raw/full-gate-launch-identity.json)
and [launch tool result](raw/full-gate-launch-tool-receipt.json) are copied
unchanged. During the initial pending phase, the live gate log was not read,
copied, hashed, or polled. The later completed log was supplied frozen and
copied without recompression. Earlier
sessions 33837 and 57482 do not establish completion for this new code.
See [gate-terminal/README.md](gate-terminal/README.md). The accepted
implementation was integrated at source commit `9130527`; both new full gates
completed: Vort573/573 steps and 6547/6549 tests, 2 skipped, and Boltha215/215
steps with 17964/17964 tests. The separate
[integration-state.json](integration-state.json) records Boltha session89884,
actual launch `4b8804`, terminal `618f84`, and exit0. Its
[original integration evidence](integration-terminal/README.md) preserves
successful FF before launch, fixed A34/core453 build inputs, dependency
`../vort`, and matching timed source3. The Vort44553 canonical above remains
unchanged.

The final candidate prepares the current-position query word for validated
prefixless linear rep/index probes. Fast eligibility requires a null Profile,
no prefix, and at least eight remaining bytes. The shared inline body preserves
the original outlined search boundary, slow/profile paths, and window checks.
The authoritative [final patch](raw/final-candidate.patch.gz) has original
SHA256 `3985e6671f1d2c54b49a141058d05a992ef25be6cfe66803b7ee0896b884925c`.
[Final source hashes](raw/final-source-hashes.json),
[final manifest](raw/final-source-manifest.json.gz), and three source snapshots
are the timed-final identity. Candidate commit is
`913052793beb696fbdbc539386a66a06793530fd`, parent
`e4b4524fdfa7f1a0bf66a63d497d95f6e863ade9`; public baseline source is
`4f7bab70fac04edbe062a18a268a09b467f65b86`, with frozen Boltha source
`453f25690f33ca4abd3d35bb0917703c22bff790`.

| Complete IPC write | Paired geomean | 95% paired log-t CI | Worst pair | Wire bytes |
| --- | ---: | --- | ---: | ---: |
| Zstd | 1.0910326766987923x | 1.081085938455283–1.1010709318126686 | 1.0843467670573663x | 24,024 |
| LZ4 | 1.0139982878257214x | 1.0012332704518694–1.0269260501595778 | 1.0038751535621895x | 72,712 |

This is one completed screen with all 20 primary and 120 control samples
retained. The [root timing grant](raw/root-timing-grant.json) fixes source,
executables, policy, and one interleaved five-pair primary run. The previous
worker was stopped before any sample. Controls were activated once after the
primary and baseline-correspondence gates passed. All 12 control geomeans meet
the declared 0.98x floor; the minimum is `repeat.l2`, 0.9982951085331451x.
Slow individual pairs and confidence intervals below parity remain in the raw
results, including `repeat.l1` worst pair 0.9571871139677097x and `repeat.l2`
worst pair 0.9770050644142644x. This does not claim improvement in every
statistic. See [summary](raw/summary.json),
[control summary](raw/controls/summary.json), and
[screen final verification](raw/screen-final-verification.json).

The final six saved test receipts pass Debug and ReleaseFast, with 34 focused
tests, 1,920 original Record cases, and 43,026 expanded Record/Profile cases.
Saved final wire receipts and complete bytes preserve both IPC codecs and
independent Arrow logical checks; control logs retain 24 independent full
Zstd decode observations. These are frozen historical results; this archive
does not rerun tests or producer scripts.

The original alias regression is preserved as
[exit-1 receipt](raw/alias-before-profile-null-receipt.json) and
[expected-7/found-8 log](raw/alias-before-profile-null.log.gz). Initial and
pre-structure sources were untimed, including the earlier indexed cache-read
form. Original [identities](raw/identities.json),
[READY text](raw/README-ready.md.gz), and
[READY identities](raw/ready-identities.json) keep their historical stage
descriptions; the final patch/source, root grant, and completed screen determine
the timed identity. No historical labels or raw data were rewritten.

The final [codegen record](raw/codegen-structure-checks.json) preserves prepared
rep/index entry input loads changing from two to one, with query restores after
extension/pricing still present. Stack reserve grows from 216 to 296 bytes;
whole `.text` grows by 1,904 bytes. This makes no stack or register-pressure
improvement claim. The measured complete operation and controls decide the
candidate screen.

The [Boltha peer](../../../../../boltha/docs/performance/arrow-ipc-prepared-query-20261217/README.md)
retains the full 247 static payloads and identities for nine excluded ELF
files. This small Vort package copies 129 payloads and indexes the remaining
118 plus all nine ELF identities in [archive-origin.json](archive-origin.json).
Top-level full trees and all caches are excluded; nested
`final-source/src/zstd/match/` snapshots are retained. See
[methods.md](methods.md) for the offline checks and exact scope.
That origin describes the initial pending-stage static screen inventory.
The independent [terminal origin](gate-terminal/origin.json) adds four source
entries sharing three stored payloads and preserves all 129 prior copied
originals and the initial inventory unchanged.
The later [integration origin](integration-terminal/origin.json) adds six
original sources sharing five stored payloads and protects 137 existing files.
Its Root gzip is copied unchanged; neither completed log is stored as plaintext.
Original ready/pending/source-push fields retain the meaning of their recorded
historical stages.

```sh
taskset -c 1,9 python3 docs/performance/zstd/prepared-query-ipc-20261217/verify_archive.py --require-peer
```
