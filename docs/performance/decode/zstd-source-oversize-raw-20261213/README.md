# Zstd Source oversized raw literals in existing pages

The released staged decoder in `663880a` admits a complete wire in
the sequence page when the checked replay still has enough room.
The oversized experiment in `b3f79ed` tries a separate sequence
loop for longer blocks. On the frozen `mozilla` L19 wire it read
25 oversized raw-literal payloads before declining the trial, then
read their payloads again in the checked path. Those payloads occupy
2,750,060 wire bytes and produce 2,994,924 plain bytes. All 25 fit
the existing literal and sequence pages. Nineteen oversized raw
blocks fit those pages in `x-ray` L19. `reymont` L19 has zero
oversized blocks.
[Previous oversized experiment](../zstd-source-staged-large-isolation-20261213/README.md)

Two local candidates implement the raw admission. `7876725` reads
the entire payload into staging and copies the literal and sequence
ranges into their final pages. `1ed3304` reads the raw fields and
sequence metadata through the Source, then reads the reverse
sequence range and the two literal ranges into their final pages.
Four-stream Huffman uses the oversized buffered route. Raw trial
I/O errors preserve retry. A rejected resident trial uses the
checked path for error ordering. Each side uses 64 KiB literal and
sequence pages and the same history and staging capacities.

## Buffered staging

The 24 cases are the full-file Silesia L3 and L19 wires from the
frozen manifest. Each probe warms retained contexts and uses 64 KiB
read and write callback caps. The pinned libzstd 1.6.0
(`01b7154f1172432f8abe9b3bb9909e14a1176b7d`) runs
`ZSTD_DCtx_reset(session_only)` plus `ZSTD_decompressStream`.
The i7-10700K measurements use one thread and Zig 0.16.0
ReleaseFast for `x86_64-linux-gnu`, `skylake+pku+sgx`.
The focused campaigns take four AB and four BA child pairs per wire.
Each accepted window records at most 1% sibling activity, exact
plaintext, input progress, unchanged guard regions and retained
workspaces. Peak RSS is per child and includes fixture and validation
buffers.

| Variant versus released staging | Cases | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Copy via staging | 24 | 1.05281x | 59.64% |
| Read into final pages | 24 | 1.05977x [1.05749, 1.06207] | 60.63% |

The direct-read comparison moves from 639.81 to 678.06 MiB/s, with
1,118.26 MiB/s for libzstd in the candidate processes. The 24-case
copy-via-staging comparison uses 13 qualified rows from CPU 7 and
the 11 remaining rows on CPU 6. Its original matrix stopped at
batch 14 after eight rejected windows. The direct-read matrix
qualifies all 24 rows on CPU 7 and retains 14 rejected windows.
[Build identities and exact samples](aggregate.json)

| Full-file case | Copy via staging / release | Direct / release | Direct / release, focused run |
| --- | ---: | ---: | ---: |
| `mozilla` L19 | 0.96450x | 0.99186x | 0.99967x |
| `x-ray` L3 | 1.68671x | 1.68671x | 1.68550x |
| `x-ray` L19 | 1.43323x | 1.43410x | 1.47001x |
| `reymont` L19 | 1.00713x | 0.98655x | 0.99272x |
| `xml` L19 | 1.00421x | 0.97883x | 1.00324x |

The copy-via-staging `mozilla` L19 regression reproduces at
0.96410x [0.95643, 0.97264]. In a separate incremental comparison,
the direct-read route improves `mozilla` L19 by 5.65% and reduces
`x-ray` L19 throughput by 2.36% against the copy-via-staging
candidate. Read callbacks increase from 4,278 to 5,821 and from 288
to 782 respectively. Total bytes read increase by 75 and 57,
respectively, for field reads. Relative to the released baseline,
`x-ray` L3 read calls fall from 3,868 to 263, and direct throughput
reaches 64.95% of libzstd. Shared ordinary loop and copy symbols have
matching normalized disassembly across the three compared builds.
Their loaded offsets differ.

## Ordinary, history, and resident controls

The 144-condition initial screen uses one AB and one BA child pair
per condition. The four ordinary groups run on CPU 12, buffered
history on CPU 15, and both resident groups on CPU 14. An
independent campaign uses four AB and four BA child pairs for each
initial point estimate below 0.98x.

| Control | Cases | Initial geometric mean | Initially below 0.98x |
| --- | ---: | ---: | ---: |
| Ordinary history output | 24 | 0.99989x | 2 |
| Ordinary staged full file | 24 | 0.99618x | 5 |
| Ordinary staged 1 MiB | 24 | 1.00213x | 1 |
| Ordinary staged 64 KiB | 24 | 0.99795x | 3 |
| Buffered history output | 24 | 0.98715x | 3 |
| Resident linear | 4 | 0.99656x | 2 |
| Resident wrapped | 20 | 0.99297x | 5 |

The first four-case control screen puts wrapped resident `nci` L19
at 0.97561x. A duplicated selector in the launcher sends the first
repeat to ordinary `x-ray` L3, which measures 1.00570x. The
corrected wrapped `nci` L19 repeat on CPU 6 reaches 1.00422x
[0.98449, 1.02647]. All three initially low buffered history cases
clear 0.98x on CPU 5, with a minimum of 0.99509x. The original
buffered history `dickens` L19 comparison put the candidate at
0.86148x and the reference in the same process at 0.86048x
relative to their counterparts in the baseline process.
[Complete initial and repeated rows](aggregate.json)

The 22 independent controls include 2 point estimates
below 0.98x. The direct-read candidate stays experimental.

| Control | Repeat / release | Paired 95% interval |
| --- | ---: | ---: |
| ordinary `primary-full`, `ooffice` full L19 | 0.97408x | [0.96238, 0.98507] |
| resident `wrapped-full`, `mr` full L19 | 0.96513x | [0.95180, 0.97932] |

The paired libzstd ratios between the candidate and baseline
processes are 0.99648x for `ooffice` and 0.97296x for `mr`.

## Remaining gap to libzstd

The current timing measures the complete Source-to-sink operation.
For `x-ray` L3, the 3,605 fewer read callbacks eliminate much of
the previous oversized-block penalty and leave the candidate at
64.95% of the reference. The published same-residency diagnostics
on an earlier decoder measured 2.01–2.44 times the retired
instructions and 2.08–2.70 times the cycles per output byte over
four cases. Those measurements include the decoder adapters and
output callbacks. Their build identity predates these two trials.
[Per-side counters](../zstd-source-sequence-page-bounds-20261213/README.md#per-side-hardware-counters)

The reference's uninterrupted output prefix serves as history inside
its sequence loop. The common path pairs the reverse FSE decode
with a fixed 16-byte literal copy and bounded wide match copies.
The Vort staged loop uses a separate current block and history
ring. It resolves matches across those regions and the dictionary,
and appends the completed block to retained history when needed.
A controlled experiment can measure an admitted contiguous-prefix
kernel with bounded fixed-width copies against the staged loop on
the same wires. Per-side instruction and cycle counts on the timed
builds would establish the remaining cost after the latest changes.
[libzstd copy loop](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/decompress/zstd_decompress_block.c#L1009-L1104)

## Validation and replay

Both local variants pass 102 ReleaseSafe Zstd Source tests and
build their ReleaseFast probes in 11/11 steps. The direct-read
cases include exact split capacity, a second-page read failure,
retry, exact output and guard bytes. The archive includes the
rejected timing windows and the first affinity launch failure.

Run the offline replay from the Vort checkout root. The raw
archive includes the candidate patches, compiler and executable
identities, isolation records, probe commands, retained memory
and peak RSS, and per-child timings and validation.

```sh
vort_epoch=docs/performance/decode/zstd-source-oversize-raw-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
