# Preservation and offline verification

The source is `/tmp/boltha-ipc-prepared-match-20261217`. The complete static
247-payload/9-ELF identity inventory comes from the independently prepared
Boltha `archive-origin.json`; every selected original was read and matched
that inventory. Omitted payloads and ELF identities are indexed without
rereading their contents. In that initial pending phase, live
`vort-full-gate.log` had no content/hash entry and was excluded. The later
frozen completed log is separately preserved under `gate-terminal/`. All
original snapshots, patches, receipts, labels, and samples
keep their original bytes.

[archive-origin.json](archive-origin.json) maps original paths to stored paths,
original/stored byte counts and SHA256 values. Context, patches, logs, manifests,
and text with whitespace diagnostics use level-9 `GzipFile` with `mtime=0` and
an empty filename. Decompression restores exact bytes; no stripping or newline
normalization occurs. The `READY-SHA256SUMS` original is retained and binds nine
final-ready artifacts. Original READY and initial identity text saying no timing
describes the earlier historical stage, rather than the completed screen.

Offline statistics use all five before/after pairs in the saved CSVs. Ratios
are before ns divided by after ns. Geomean is `exp(mean(log(ratio)))`; the
95% paired log-t interval uses `t4 = 2.7764451051977987`. The verifier checks
all times, pair ratios, both CI bounds, worst pairs, medians, ordinal/trial
coverage, fixed iteration counts, and the declared acceptance floors. The
baseline anchor stays 4,156,116 rows/s, with the original 15% correspondence
band. No sample, anchor, source, or policy is changed; no rerun or calibration
occurs.

Full saved IPC wires are compared by bytes and original identities. All 12
controls retain before/after complete bytes and 4 KiB raw inputs. The verifier
matches 24 saved independent decoder byte counts and SHA256 outputs to those
inputs; it never invokes Arrow, Zstd, test binaries, or historical scripts.
Recorded six final test exits, final build/wire exits, primary/control terminal
results, the original alias exit1, and generated-code fields remain separately
checked. Slow control pairs and intervals below parity remain evidence.

Read-only Git checks use fixed public source `4f7bab`, the original base
`23b9a105`, parent `e4b4524`, and private candidate `9130527`. They compare
`src`, `build.zig`, and `build.zig.zon` at fixed objects, validate three committed
candidate blobs against saved snapshots, and check source manifests. If a
private object is unavailable, that Git part is explicitly reported skipped;
snapshot/hash/manifest verification still works. The verifier does not require
future main HEAD to equal the recorded rebase parent or restrict its later
history.

`compile()` and `bash -n` check saved script syntax without executing their
producer code. Pack and verification run on CPU `1,9`. All new files receive
a whole-directory `git diff --no-index --check` against an empty directory.
[checksums.txt](checksums.txt) covers every package file except itself.
`--require-peer` additionally compares all copied originals, the complete
identity inventory, and exact canonical bytes with the Boltha peer.

The canonical [gate-state.json](gate-state.json) now records
`FULL_GATE_COMPLETED`, session 44553, terminal `b18ceb`, exit 0, and paths to
the unchanged original receipts. Initial pending metadata remains historical
evidence. The root supplied frozen completed files; this archive never polls
or runs the gate.

[gate-terminal/origin.json](gate-terminal/origin.json) protects 130 existing
raw/initial-origin files and maps the original direct JSON, final JSON,
plaintext log, and Root `.gz` to three stored payloads. Root's original gzip
is copied unchanged, not recompressed. The plaintext log is recovered in
memory for its 266,518-byte SHA256 and summary, and is never stored as text.
The original closed-tool result has no session field. The actual final metadata
and unchanged launch bind session44553, source913/E4, source3, and the log.
`recorded_at_utc` is retained exactly; no unrecorded end time or tool payload
is invented. [verify_gate_terminal.py](gate-terminal/verify_gate_terminal.py)
is reused by both repositories. It checks 573/573 steps succeeded and
6547/6549 tests passed with 2 skipped. That independent terminal evidence covers
the new Vort gate. The later completed Boltha integration is separately bound
below; the Vort canonical remains unchanged.

[integration-state.json](integration-state.json) records completed session89884
after successful integration at source913. Its original launch identity,
launch-tool result `4b8804`, closed-tool result `618f84`, final metadata, and
Root gzip are independently preserved in
[integration-terminal/](integration-terminal/README.md). The original actual
launch-tool file was supplied before final closure, rather than manufactured
from ready-to-launch metadata. The terminal direct original has no session
field. Both new full gates completed: Vort573/6547+2skip and Boltha215/17964.

The integration helper checks the original log identity (37409 raw bytes,
1975 stored bytes), source913 and saved source3, unchanged Vort44553 artifacts,
and fixed Boltha453/A34 `src`/`build.zig`/`build.zig.zon` equivalence with actual
`../vort` dependency. It reads fixed Git objects only and makes no process,
current-HEAD, or future-main constraint. The independent integration origin
protects 137 existing files; original samples, aliases, initial-stage metadata,
and 44553 canonical bytes remain unchanged. Original source-push booleans and
ready/pending text describe historical recording stages, rather than a live
publication state. Peer checks compare the independent state and five stored
original integration payloads byte for byte.

No producer run, new gate, build, test, perf, timing, Git write, or old-directory
write occurs in this archival work. Full offline verification compares the
completed canonical bytes and stored terminal originals with the Boltha peer.
