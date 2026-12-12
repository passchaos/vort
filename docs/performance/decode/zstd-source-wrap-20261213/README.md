# Zstd Source wrapping output history

The primary comparison enables `history_as_output` in baseline `a17fe5b`
and candidate `b42546c`. The candidate extends that option to
dictionary-free frames whose content size is unknown or exceeds their
window. The caller provides the same history and entropy workspaces,
with capacity for two extra blocks in the history slice.

A block reserves one effective maximum block outside the live window.
When the tail is too short, the reservation starts at offset zero and
preserves the previous run's visible suffix. A backward match can seed
from that suffix, continue into the new prefix and overlap its own output.
The reservation becomes history after block validation and stays leased
until sink delivery. A source retry reuses the same reservation and
keeps the prior visible history intact.
[libzstd wrap after draining](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L2320-L2336) · [Workspace contract](../../../formats/zstd-source-output.md#resume-writes-within-a-frame)

## Matched throughput

| Full-file condition | Rows | Baseline MiB/s | Candidate MiB/s | Candidate / baseline | Candidate / libzstd 1.6.0 |
| --- | ---: | ---: | ---: | ---: | ---: |
| All Silesia L3/L19 | 24 | 393.83 | 428.32 | **1.08757x** | **0.38187x** |
| Arena admitted | 20 | 384.50 | 425.89 | 1.10764x | 0.38108x |
| Frame fits linear history | 4 | 443.98 | 440.66 | 0.99253x | 0.38582x |

The all-row paired interval is [1.08105, 1.09397]. The interval
resamples inner timing pairs within the fixed corpus and process orders.
The AB and BA fits are 1.08631x and 1.08883x. The reference geomean
during candidate trials is 1,121.64 MiB/s, up from 1,106.78 MiB/s in the
baseline trials. The primary campaign used CPU 15. The accepted batches
had CPU 7 sibling busy time from 0.5564% to 0.8468%; a rejected attempt
had 1.1876% and remains in the archive.
[Primary paired samples](primary.json)

The comparison uses warmed caller-owned contexts on one logical CPU of
an i7-10700K development host. Source and sink callback caps are 64 KiB.
Vort is compiled with Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu`
and `skylake+pku+sgx`. Both sides decode the frozen Silesia wires
generated at Zstd L3 and L19. Each child checks exact input consumption,
callback byte and call counts, plaintext and guard bytes. The reference
is pinned to libzstd 1.6.0 revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`. Its stream session resets
per frame and reuses the same bounded input and output callback adapters.

The decoder object grows from 19,112 to 19,136 bytes. The full-file
candidate probe adds 262,144 bytes of history capacity per row. Its
process peak RSS increases 0.19% geometrically across the 24 primary
rows and both outer orders. That RSS includes the fixture buffers and
both decoders in each child. Four
frames already fit in their original windows and use the linear path.
The reference block lengths predict 7,136 directly placed blocks out of
7,153; 19 frames actually wrap, 103 times in total. The ring-write
accounting decreases from 397,066,499 to 250,949 bytes.
[Block and wrap coverage](../zstd-source-output-history-20261213/README.md#how-the-workspace-is-used)

## Validation

The native Debug, ReleaseSafe and WASI sink contracts each pass 14 tests.
The wrap fixture tests exact capacity and capacity minus one byte,
unknown-size and declared long frames, two wraps, maximum distance, a
match crossing old suffix and new output, unfinished input, sink short
writes and failures, checksum and guards. The combined native, i386 and
WASI Source and history gate passes 520 tests. The default, upstream
golden and 128 MiB long-history libzstd differential lanes pass.

The native root suite covers all 6,268 test indices. Debug passes 6,264
with two skips. Two long Brotli resource cases pass in focused ReleaseSafe
builds. Two auxiliary native artifacts pass seven additional tests.
The archived coverage records each worker's terminal results.
`zig build -j9 check check-wasm --summary all` passes all 568 build steps
and 240 tests. The three libzstd differential runs each pass 11 steps
after rebasing.

## Controls and repeat measurements

| Control | Rows | Candidate / baseline | Paired 95% interval |
| --- | ---: | ---: | ---: |
| 64 KiB history as output | 24 | 1.00502x | [1.00246, 1.00772] |
| 1 MiB history as output | 24 | 1.00073x | [0.99836, 1.00300] |
| Full-file default Source | 24 | 1.00327x | [0.99828, 1.00774] |

Control probes use identical history and page capacities on both sides. The
caller-buffer probe is byte-identical to the prior probe, including its
full-file SHA-256. The Source probe's `.text` grows from 759,001 to 765,545
bytes. The 24-byte decoder state increase applies to both Source modes.

Four initial rows fall below 0.98x and are retained. An independent CPU 2
campaign repeats all four with four AB and four BA process pairs per row.
Every repeat point estimate meets 0.98x. The full-file `reymont` L19
frame fits the linear history path. Its repeated interval spans the 0.98x
threshold, and the AB and BA estimates remain 0.96754x and 0.99410x.

| Row | Initial ratio | Repeat ratio | Repeat paired 95% interval |
| --- | ---: | ---: | ---: |
| `reymont` full-file L19 | 0.96810x | 0.98073x | [0.96321, 0.99723] |
| `dickens` 1 MiB L19 | 0.97333x | 0.99335x | [0.98764, 0.99860] |
| `nci` 1 MiB L19 | 0.96102x | 1.00465x | [1.00087, 1.00913] |
| `samba` 1 MiB L3 | 0.97043x | 0.99973x | [0.99627, 1.00316] |

The fixed schedule allows up to eight attempts per batch. A batch selects the
first complete attempt with sibling occupancy at most 1% and no observed
competing build or test. The archive retains the five rejected control
attempts and one rejected weak-row attempt alongside the primary rejects.
[Control and repeat statistics](aggregate.json)

## Replay

Use a checkout containing the recorded `tools/decode` helpers. The archived
samples replay independently of the live probe binaries or fixture files.

```sh
vort_epoch=docs/performance/decode/zstd-source-wrap-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
python3 "$vort_replay_dir/run-wrap-ab.py" --replay --out-dir "$vort_replay_dir/primary"
python3 "$vort_replay_dir/run-wrap-ab.py" --replay --out-dir "$vort_replay_dir/controls"
python3 "$vort_replay_dir/run-wrap-repeat.py" --replay --out-dir "$vort_replay_dir/weak-repeat"
python3 "$vort_replay_dir/summarize.py" "$vort_replay_dir" "$vort_replay_dir/replay-model" |
  cmp - "$vort_epoch/aggregate.json"
python3 "$vort_replay_dir/replay-model/wrap-coverage.py" "$vort_replay_dir/replay-model" |
  cmp - "$vort_replay_dir/replay-model/coverage/wrap-projection.json"
python3 "$vort_replay_dir/native-coverage.py" "$vort_replay_dir" |
  cmp - "$vort_replay_dir/native-coverage.json"
```
