# Archive notes

The frozen source is `/tmp/boltha-ipc-match-front-linear-20261217/evidence`.
Its 190 files include `SHA256SUMS`, which covers the other 189 files. All 189
original entries were checked without a mismatch before copying. The original
checksum file SHA256 is
`2ad91694a29582d158f24248f66d2d15b369378fecfcf9631726d8ca5e8102e9`.
It remains byte-identical at [raw/SHA256SUMS](raw/SHA256SUMS).

[origin.json](origin.json) maps all 71 copies to their original relative paths,
byte counts, original SHA256 values, and archive SHA256 values. It also lists
every omitted original file and its hash. In particular, source manifests,
patches, disassembly, and selected raw logs have `.gz` appended to their
original names beneath `raw/`. The source snapshot mapping is
`candidate-source-inline-fixed/zstd/match/*.zig` to `source/zstd/match/*.zig`.

Gzip copies use Python standard-library
`gzip.compress(original_bytes, compresslevel=9, mtime=0)`. Decompression restores
the exact original bytes, including patch context and any original whitespace.
The archive does not call `rstrip`, normalize line endings, or rewrite raw
metadata. Newly authored Markdown, JSON, and Python use LF without trailing
whitespace. Copied historical scripts are evidence, and are syntax checked
only.

The whole-directory `git diff --no-index --check` found one original text
diagnostic: `raw/verify-inline-fixed.py:42`, a new blank line at EOF. That script
is now preserved as
[raw/verify-inline-fixed.py.gz](raw/verify-inline-fixed.py.gz), with the exact
original 1,662 bytes and SHA256
`8cf52367b37f90ea45d3bc127a57aae533016002fe453af8d688420cd08570b5` after
decompression. Its deterministic gzip SHA256 is
`8745e9b5bada19a3d09ec67d3cd9eca8a2f5d03ca52ab391908eb6439f0ec408`.
No original whitespace or source bytes were changed. The offline verifier
syntax checks these decompressed bytes with `compile()` and does not execute
the script. The package now has 32 gzip copies; `origin.json` records every
mapping. Full-directory whitespace checking uses an empty directory against
this root, so it covers all newly added files.

[archive-identity.json](archive-identity.json) keeps committed source identity
and the documentation-only baseline rebase separate from the original timed
identity. Read-only Git checks establish that `89a6421` changes exactly three
source paths and that their blobs equal the accepted snapshots. Raw metadata
continues to say baseline `86f310a8`, production `48768f4`, and timed after hash
`2b469362...c79f9828`; none of these values was replaced with the rebased commit.

The primary result, control result, policy, sample CSVs, accepted-source receipts,
and the first failed generated-code receipt are copied as originally recorded.
The failed initial source and the separate rejected V1 result are never used
to assert accepted-source timing or validation. Historical raw descriptions
of no full gate or no commits refer to the original frozen screen. The original
`archive-identity.json` integration-status text and current453 policy/sidecar
also describe their historical pre-terminal epochs. The current full gate
status is completed as stated in this package's README and canonical JSON.

Session 33837 was owned and polled elsewhere by `screen_inline_match_front`.
This archive agent copied the owner's frozen completed files statically and
did not poll or run the gate. The earlier completed session 65441 is not proof
for the new candidate. Three static launch receipts supply the actual command, worktree, log-path
string, PID, start time, launch tool chunk, commit/rebase identities, and three
source hashes. They are copied byte for byte under `gate-launch/` and indexed
separately as `supplemental_static_receipts` in `origin.json`; they do not alter
the frozen 190-file screen inventory. The actual launch chunk is `f49636`,
session 33837, PID 3045309, started at
`2026-12-17T04:01:02.457099+00:00`. Their historical `state: running` records
the launch state and does not assert a current live state. All three launch
files remain byte-identical. Launch is not a terminal result; the later actual
terminal files below establish completion. No gate payload is fabricated here.

The five frozen terminal artifacts are independently mapped in
[gate-terminal-origin.json](gate-terminal-origin.json): the original
[terminal receipt](gate-terminal/vort-full-gate-terminal-receipt.json),
[final verification](gate-terminal/vort-full-gate-final-verification.json),
[full gate log](gate-terminal/vort-full-gate.log.gz),
[freeze check log](gate-terminal/vort-evidence-freeze-check.log.gz), and
[original manifest](gate-terminal/vort-full-gate-SHA256SUMS). The original
manifest includes `vort-full-gate-result.md`; that file is explicitly omitted
to avoid unpackaged links. Both logs use `GzipFile` with `mtime=0`, an empty
filename, and level 9, preserving all original bytes without stripping.

The terminal receipt records state completed, exit 0, and end time
`2026-12-17T06:13:44.776839+00:00`; it has no session field and was not edited.
The actual final verification binds session 33837, terminal chunk `52d85a`,
the three timed source hashes, HEAD `89a6421`, origin `f835b312`, and log
266,482 bytes with SHA256
`cfc04a06a1aeed586b5b845140599a34fa39bf3ae10a2ab3a1088e8531bacc44`.
Its summary is 573/573 steps succeeded and 6544/6546 tests passed, 2 skipped.
Frozen-screen checks report all 189 manifest payloads passing, 190 actual
files, and no writes; the freeze log retains all 189 `OK` records.

The canonical filename `vort-final-gate-pending.json` is retained for old links,
but its content is now `completed`, exit 0, with a string path to the unchanged
original terminal receipt. The terminal sidecar records its pre-update and
post-update hashes and protects 82 existing raw/source/launch/current-summary
files. The original current453 sidecar's canonical hash is checked as the
pre-terminal historical hash rather than rewritten. Current453's 26 samples
and the old 754 screen's 140 samples remain separate. This archive describes
the frozen gate and source identity, without tracking the parent integration.

[checksums.txt](checksums.txt) covers every file in this archive except itself.
After an authorized metadata or gate update, regenerate that list over the
complete package, then rerun `verify_archive.py`. The verifier uses saved
samples and frozen terminal files; it never reruns their historical producer
scripts or the full-library gate.
