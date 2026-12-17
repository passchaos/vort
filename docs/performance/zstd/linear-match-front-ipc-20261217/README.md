# Zstd linear match frontend: accepted candidate, 2026-12-17

Decision: **ACCEPT_CANDIDATE; frozen full Vort gate 33837 completed, exit 0**.
The canonical current gate record is [vort-final-gate-pending.json](vort-final-gate-pending.json):
session **33837**, `status: completed`, `exit_code: 0`, and the actual
[terminal receipt](gate-terminal/vort-full-gate-terminal-receipt.json).
The filename retains `pending` for compatibility with existing links; its
content now records completion. Actual terminal chunk `52d85a` reports
**573/573 steps succeeded; 6544/6546 tests passed (2 skipped)**. The original
[final verification](gate-terminal/vort-full-gate-final-verification.json)
binds session, committed/timed source hashes, and the frozen
[full gate log](gate-terminal/vort-full-gate.log.gz). The terminal receipt is
copied unchanged and has no added session field or manufactured payload.
Historical session 65441 is not used as evidence for this candidate.

The gate's actual static launch receipts are preserved under
[gate-launch/vort-full-gate-start-receipt.json](gate-launch/vort-full-gate-start-receipt.json),
[gate-launch/vort-full-gate-session.json](gate-launch/vort-full-gate-session.json),
and [gate-launch/vort-save-rebase-receipts.json](gate-launch/vort-save-rebase-receipts.json).
Launch tool chunk `f49636` recorded session 33837, PID 3045309, source commit
`89a6421`, and start time `2026-12-17T04:01:02.457099+00:00`. Its command is
`taskset -c1-6,9-14 zig build -j2 test check check-wasm --summary all` in
`/home/passchaos/project-z/vort-ipc-match-front-linear-20261217`. Launch
establishes identity; the owner's later frozen terminal files establish the
final result. This archive agent copied those completed files statically and
did not poll or run the gate.

This V2 candidate gives linear `findBest` probes the existing first-eight-byte
frontend and keeps optimal probes behind the original outlined matcher boundary.
The accepted correction marks `matchAtBlock` inline before timing. The
authoritative patch is [raw/candidate-inline-fixed.patch.gz](raw/candidate-inline-fixed.patch.gz),
with uncompressed SHA256
`f1a4bc211305696f218dc890bacc6c9505a888fa1d2ec3cbf78c3993aa837b82`.
The timed after-binary SHA256 is
`2b469362860b390e2e8b4934391460e33f97624a302abeaddf019e21c79f9828`.
No timing was performed while assembling this archive.

| Frozen primary result | Paired geomean | 95% paired log-t CI | Wire bytes |
| --- | ---: | --- | ---: |
| Full Boltha Zstd IPC stream write | 1.1580122034185203x | 1.1385665870684665–1.1777899320925505 | 24,024 |
| Full Boltha LZ4 IPC stream write | 1.0043444164119317x | 0.9940097268265792–1.0147865554577302 | 72,712 |

All 12 public Zstd control rows meet the predeclared paired-geomean floor of
0.98x; the lowest row is `repeat.l1`, 0.993002185433518x. The frozen screen
retains every sample: 20 primary samples and 120 control samples, 140 total.
There are five interleaved pairs per row, with the original iteration counts
and warmups. These are the original measurements, copied from
[raw/summary.json](raw/summary.json) and
[raw/controls/summary.json](raw/controls/summary.json).

The raw accepted-source receipts report the corrected focused and Record/Profile
differentials passing in Debug and ReleaseFast, full IPC wire/logical-value
checks passing, all control wires passing an independent Zstd decode, and
generated-code check `790915` exiting 0. Their commands and actual receipts are
preserved in [raw/final-terminal-receipts.json](raw/final-terminal-receipts.json)
and the copied logs. These receipts cover the frozen screen. Completed full
Vort gate evidence is separately indexed in
[gate-terminal-origin.json](gate-terminal-origin.json).

Three source snapshots match commit
`89a642174865f34d6d310881ee299293fda0c68f` byte for byte. That commit has parent
`f835b31293cdeb8b72f772e9792d9fac6e775a9e`. The rebase from the measured raw
baseline `86f310a8f206dddb1324661afb8d9543d9fe5d6b` to `f835b312` changes only
documentation; `git diff --exit-code ... -- src` is empty. The raw production
revision `48768f4f32da87de639a21752e5bd67151bf1ee4` and raw baseline `86f310a8`
also have identical `src`. [archive-identity.json](archive-identity.json)
records this relationship separately; copied raw identity files retain their
original revision values. This relationship does not create a new measurement.

V1 remains a separate frozen **REJECT**. Initial V2
[raw/candidate.patch.gz](raw/candidate.patch.gz), failed generated-code receipt
[raw/generation-attempt1-terminal.json](raw/generation-attempt1-terminal.json)
(`15860a`, exit 1), and `pre-inline-fix/` artifacts are preliminary evidence and
were never timed. They are not the accepted patch or accepted source. The
initial patch and actual failure receipt are retained here; the other omitted
artifacts are indexed in [origin.json](origin.json).

The corresponding Boltha package is
[arrow-ipc-match-front-linear-20261217](../../../../../boltha/docs/performance/arrow-ipc-match-front-linear-20261217/README.md).
This small Vort package copies 71 of the frozen source's 190 files and indexes
the 119 omitted files with their original hashes. Three independently hashed
static launch/save/rebase receipts and five frozen terminal artifacts supplement
that frozen inventory. It excludes executables, caches, worktrees, and
`vort-full-gate-result.md`; the latter would introduce unpackaged links. See
[archive-notes.md](archive-notes.md) for preservation and verification details.

A separate [current Boltha 453 epoch](current453/README.md) now records fresh
Vort `f835b312`/`89a6421` complete IPC measurements: Zstd geomean
1.1653201618135371x, 95% CI 1.1553938192828273–1.1753317845962203; LZ4 geomean
0.991980261124313x, CI 0.9698996346315618–1.014563572687667, worst pair
0.962062250821431x. Its 20 primary samples and six reference samples remain
separate from the original Boltha 754 screen's 140 samples. The original
derived baseline label 3394391 and corrected predeclared label 3503713 are both
preserved; baseline median 3561676 gives corrected correspondence
1.0165433070573988x. Current `.text` is 2570301 to 2572221, a 1920-byte delta.
The three-pair reference median ratio 4134011/23644304 = 0.17484172932305386x
is a separate observation. See the
[Boltha current453 peer](../../../../../boltha/docs/performance/arrow-ipc-match-front-linear-20261217/integration-current453/README.md)
and independent [current453-origin.json](current453-origin.json). The current453
addition left original accepted-source evidence and the then-pending gate
fields unchanged. Its original sidecar retains those historical hashes; the
later authorized terminal update is independently recorded in the terminal
sidecar.

The accepted implementation was integrated at source commit
`4f7bab70fac04edbe062a18a268a09b467f65b86`, rebased on `ab55f7f`. Both full
gates completed: frozen Vort gate 33837 and Boltha integration gate 57482.
The independent [Boltha integration verification 57482](boltha-integration-final-57482/README.md)
preserves eleven original files and the complete launch/execution/terminal
record chain: `efbf3f` to `a8d649`, exit 0, 215/215 steps succeeded and
17964/17964 tests passed. Its delivery build inputs match gated Vort `89a6421`
and its three original source hashes. The earlier cancelled 43280 attempt and
empty log are retained with their reason and excluded from validation. See
the [Boltha integration peer](../../../../../boltha/docs/performance/arrow-ipc-match-front-linear-20261217/integration-final-57482/README.md).
Frozen Vort gate 33837, the original 754 screen, and current453 remain separate
and retain their original source identities.

Run the read-only offline verifier from any directory:

```sh
python3 docs/performance/zstd/linear-match-front-ipc-20261217/verify_archive.py
```

It uses Python's standard library, Git, and Bash. It verifies every local
checksum, decompressed original hashes, three committed source blobs, raw
identities, all 140 samples and summary statistics, historical receipts, and
the completed gate record and frozen log binding. It checks copied Python and Bash syntax, including
decompressed historical scripts, without executing benchmark or build scripts.
Add `--require-peer` after the Boltha
README is ready to require the relative peer link to resolve. It does not
compile, benchmark, access caches, or poll a session.
