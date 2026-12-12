# Zstd Source output and history reuse

The baseline is `5889a1e` and the candidate is `211844e`. Source
sink decoders retire the terminal block's history write and keep its
staged lease through delivery and footer validation. Frame and seek
executors retain their history contract.

`history_as_output` lets the sink borrow plaintext from its history
workspace. It reserves a full effective maximum block in the unused
suffix of an admitted dictionary-free frame with a known size that fits
the window. Successful execution advances the history prefix in place.
The ring path handles an unknown size, a dictionary or insufficient
contiguous tail space. The option requires sink backing disjoint from
mutable workspaces. [Public ownership contract](../../../formats/zstd-source-output.md#resume-writes-within-a-frame)

## Matched results

| Source mode | Callback cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Gain | Paired 95% interval |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Default | 64 KiB | 72 | 373.31 | 385.47 | 1,229.23 | **1.03257x** | [1.02988, 1.03519] |
| Default | 4 KiB | 12 | 409.74 | 421.90 | 1,350.18 | **1.02966x** | [1.02611, 1.03327] |
| History as output | 64 KiB | 72 | 373.60 | 415.75 | 1,226.29 | **1.11283x** | [1.11025, 1.11539] |
| History as output | 4 KiB | 12 | 406.40 | 450.50 | 1,328.71 | **1.10853x** | [1.09697, 1.11951] |

The default path reaches 31.36% and 31.25% of libzstd throughput.
History-backed output reaches 33.90% and 33.91%. At 64 KiB callback
caps its 1 MiB group improves 1.17491x, with 1.18909x on `ooffice`
1 MiB L19. The full-file group gains 1.05628x. With history-backed
output, the 64 KiB plaintext, 1 MiB and full-file groups reach 30.29%,
36.52% and 35.23% of the reference throughput respectively.

The smallest default ratios are 0.99035x at 64 KiB and 0.99473x at
4 KiB. The smallest history-backed 4 KiB ratio is 1.00779x.
At 64 KiB, full-file `nci` L3 and L19 initially measure 0.95621x
and 0.94718x. Both frames use the normal ring because their output is
larger than their windows. The same initial process orders also slow
down libzstd. Independent repeats on CPU 10 with four AB and four BA
process pairs reach 1.01191x and 1.00835x at 0.3132% sibling busy.
The original rows remain in the aggregate.
[Paired statistics](aggregate.json) · [Weak-row repeats](aggregate-screens.json)

All eight caller-buffer controls clear 0.98x, with a minimum of
0.99773x. The archived controls are the previously qualified CPU 1
run. Its baseline and candidate probe digests match both current
caller-buffer binaries byte for byte. The Source retained decoder
stays at 19,112 bytes and all reported workspace capacities match.
The Source probe's `.text` grows from 748,809 to 759,001 bytes.

## How the workspace is used

The archive verifies exact decoded block lengths with the pinned
libzstd block API and applies the measured Vort workspace limits.
It calculates the ring writes for each path under the frozen
layout.

| Plaintext size group | Frames using history-backed output | Blocks placed in history | Default ring writes (bytes) | Enabled ring writes (bytes) |
| --- | ---: | ---: | ---: | ---: |
| 64 KiB | 24/24 | 24/24 | 0 | 0 |
| 1 MiB | 24/24 | 409/423 | 22,780,465 | 39,148 |
| Full file | 4/24 | 335/7,153 | 422,084,112 | 397,066,499 |

Terminating blocks already retire the ring write in default mode.
The largest coverage from the contiguous reservation is in the 1 MiB
group.

libzstd's buffered stream decoder starts the next block at the
beginning of the output buffer after draining a block that left less
than one maximum block of tail space. At the discontinuity it retains
the preceding suffix as external history. Its buffer sizing includes
room for a full window, two blocks and wide-copy padding. Vort's exact
copy kernels allow an initial model with a full window and two blocks.
At each wrap, the old prefix exceeded `window + block_max`, so the
next full reservation fits below the still-visible suffix. The model
checks that same disjointness for every later reservation.
[Sizing and wrap in libzstd](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress.c#L1969-L1984) · [External history mapping](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L2281-L2288)

On the frozen full-file block lengths, extending the layout to the 20
frames larger than their history buffers gives 7,136 of 7,153 direct
blocks. Nineteen frames wrap 103 times in total. The added contiguous
reservation is at most 256 KiB per frame above the current history
capacity, and the model projects 250,949 remaining ring-write bytes
versus the implemented path's 397,066,499. This is placement and byte
accounting. Throughput and total workspace still need implementation
and measurement, including commit and retry across a wrap.

libzstd also borrows complete compressed spans already available in
its input page. Full-file `x-ray` L19 previously measured 2,824 Vort
Source callbacks and 79 reference callbacks for nearly equal input
traffic. A resident immutable compressed span would let Vort test the
same contiguous input path. Callback-only input needs its current
validation and read-failure order, including the forward FSE metadata
cursor followed by the reverse stream.
[Previous libzstd data-flow comparison](../zstd-source-hash-ring-20261213/upstream.md)

## Code layout and isolation

The terminal-only screen reaches 1.00263x over 12 fixed rows. The first
combined build regresses across the full matrices, with 0.79747x in
default mode and 0.83645x when enabled at the 64 KiB cap. Its profile
on full-file `dickens` L3 attributes 41.38% of sampled self cycles
to the out-of-line sequence cursor. Moving whole block functions out
of the sink loop alone leaves that cursor call out of line. The
accepted build compiles distinct history and staging loops and
inlines the sequence cursor and sequence admission in both.
The archive includes both rejected builds, their raw samples, profile
records and symbol sizes.

The final runs split the fixed 84-row schedule into 12 batches of seven
rows. Each batch keeps its first attempt with at most 1% sibling busy
and no observed competing build or test. The same paired sampling
applies to each attempt. The runner retains all failed attempts and
uses the CPU counters to choose a batch. The adopted CPU 7 samples
have 0.4253% busy ticks on CPU 15 in default mode and 0.4770% in
history-backed mode. They repeat four and one batches respectively.
The archive also retains the initial whole-matrix runs on CPU 1 and
CPU 4.

The tests use Zig 0.16.0 ReleaseFast for `x86_64-linux-gnu` and
`skylake+pku+sgx` on an i7-10700K. The 72 primary conditions cover
12 frozen Silesia files, three size classes and Zstd L3 and L19.
Both paths use retained contexts on one pinned logical CPU and time
decode through the same Source and sink adapters. The reference resets
its DStream for each frame with `ZSTD_reset_session_only`. The frozen
manifest records the encoded lengths and wire digests for all rows.
Each child reports decoder context and buffer capacities separately
from process RSS. The host is a development machine.
Each AB and BA child retains two warmups and six timed pairs. The
interval resamples inner pairs within the fixed corpus and process
orders. Tests compare exact consumption, plaintext, output guards,
physical callback traffic and retained workspace sizes.

## Validation

Native, i386 and actual WASI Source and history suites pass, with
520 tests reported by the build. Targeted two-block cases compare
exact leased addresses, prefix history, pending output and
checkpoint on source faults, short writes, footer retry and short
arena tails. The second block references the first and overlaps its
own output. libzstd differential runs include the frozen upstream
goldens, 131,158 nonempty truncated prefixes and 128 MiB window cases.

The native root suite covers all 6,268 test indices. It passes 6,264
with two skips under Debug, and runs two long Brotli resource cases
in focused ReleaseSafe builds. Two auxiliary native test artifacts
pass seven additional tests. The archived coverage verifies the root
test index, name and terminal result for each worker. The combined
`zig build -j9 check check-wasm --summary all` passes all 568 build
steps and 240 tests. The three post-rebase libzstd differential runs
also pass all 11 build steps each.

## Replay

Run from the Vort checkout with its recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-output-history-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_replay_dir/replay-screen.py" "$vort_replay_dir"
python3 "$vort_replay_dir/native-coverage.py" "$vort_replay_dir"
python3 "$vort_replay_dir/lease-coverage.py" "$vort_replay_dir" history-output-batches
python3 "$vort_replay_dir/wrap-coverage.py" "$vort_replay_dir"
```
