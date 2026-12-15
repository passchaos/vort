# Zstd absolute Huffman bit cursors

Absolute bit positions reach **1.002957x** target GM against the
previous width-specific loops, conditional 95% interval
**[1.001662, 1.007532]**. SAO reaches 1.177800x cold and 1.184767x
prepared versus production, below the 1.20x repair floor. XML is
0.979424x production. The trial stays experimental.

## Algorithm and validation

The predecessor's [width-9 and width-10 loops](../zstd-huf-width-batches-20261216/README.md)
record the first-phase shift, then add it to the second-phase shift
when publishing a byte offset and padding. The trial keeps one
remaining-bit position for each of the four streams. The active
word ends at the next byte boundary. At the bridge it subtracts
padding plus the first symbols' lengths from this aligned position.
After the second phase it subtracts those symbols' lengths. The
compressed cursor is exact at both boundaries.

The same first five symbols and second seven or six use a 16-byte
window within each input stream. The 241-bit cutoff is equivalent
to a rounded end byte of at least 31. The shortest output lane and
all four input bounds guard each group. The caller owns private
literal scratch. The stock public-output, Source and other-width
paths keep the previous behavior.

Two independent schedules replay 307 original blocks from the sealed
symbol lengths. The bit-position model matches the predecessor's
input window count, retreats and checked tails. It records 371,728
SAO windows and 5,176 X-ray windows. ReleaseSafe tests cover all pad
alignments, both cursor updates, the sentinel splice, truncated
and mutated streams, complete outputs and out-of-range guards. Both
groups pass 14/14 and 13/13. The ReleaseFast probe builds in 11/11
steps and passes all 144 frozen public correctness conditions.
Debugger observations confirm 228 width-9 and 76 width-10 calls per
SAO decode. X-ray uses width 10 once, NCI and XML use width 9 once,
and Dickens makes zero calls.

## Exact native code

| Body | Emitted function bytes | Loop instructions | Static stack references | Conditional jumps | Six-bit register masks |
| --- | ---: | ---: | ---: | ---: | ---: |
| Previous width 9 | 2,352 | 428 | 34 | 5 | 8 |
| Bit cursor width 9 | 2,042 | 401 | 24 | 5 | 0 |
| Previous width 10 | 2,248 | 404 | 34 | 5 | 8 |
| Bit cursor width 10 | 1,885 | 375 | 22 | 5 | 0 |

The new x86-64 shape preserves the complete linked stock loop bytes.
The compiled width-9 loop keeps three first-phase counts in stack
slots across the second phase. It folds the two source subtractions
into one late sum and subtraction. The narrower type's repeated
masks disappear and the total explicit stack references fall.
Source-level cursor publication and actual register scheduling are
separate. The raw archive binds each measured ELF range and exact loop
backedge.

## Matched end-to-end throughput

| Original frozen condition | Cursor / production | Width / production | Cursor / width | Cursor / libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.177800 | 1.171911 | 1.005026 | 0.780580 |
| SAO full L3 prepared | 1.184767 | 1.175841 | 1.007590 | 0.781635 |
| Dickens 1 MiB L3 prepared | 1.008367 | 1.006645 | 1.001711 | 0.863962 |
| Mozilla full L3 prepared | 1.012827 | 1.015334 | 0.997531 | 0.800791 |
| NCI 64 KiB L19 cold | 1.023854 | 1.032789 | 0.991349 | 0.647907 |
| X-ray 64 KiB L3 prepared | 1.034987 | 1.014354 | 1.020342 | 0.924248 |
| XML 64 KiB L19 cold | 0.979424 | 0.976893 | 1.002592 | 0.771324 |

All seven rows qualify. The archive retains nine windows and 486
children, including two SMT rejections. Each window runs six
permutations with three fresh children per role, each with two
warmups and six measured Vort/reference pairs. Minimum combined
time selects the child per role and permutation. The first window
with no more than 1% SMT sibling activity qualifies in CPU order
11, 2, 13, 4, 6. The 2,000-resample interval conditions on these
windows and child selections. Cursor/production target GM is
1.092609x with interval [1.091309, 1.099490]. The SAO and XML gate
failures end evaluation at the seven-row throughput screen.

## Isolated decode counters

The four-role PMU pass compares production, the previous width-specific
probe, the bit-cursor probe and the earlier inline probe. It retains
eleven windows, three rejected, with two eligible cores per condition.
All selected event groups have equal enabled and running times.
The figures below are whole decode-batch counts per output byte,
relative to the previous width-specific executable.

| Frozen case | Instructions | Retired branches | Cycles |
| --- | ---: | ---: | ---: |
| SAO cold | −2.07% to −2.06% | within 0.01% | −1.63% to −0.88% |
| SAO prepared | −2.07% to −2.06% | within 0.01% | −1.32% to −0.94% |
| X-ray prepared | −4.69% to −4.68% | within 0.02% | −2.59% to −2.25% |
| NCI cold | −0.37% | within 0.01% | +0.39% to +0.77% |

## NCI cold profile and next path

Separate NCI 64 KiB L19 cold profiles run 20,000 decodes per paired
batch with two warmups and six measured pairs. Both probes qualify
on CPU11 at 0.33% and 0.83% sibling activity. The 997 Hz `cycles:u`
capture gives 5,637 production-process samples and 5,670 cursor-process
samples, including their respective co-run reference decodes. Original
sample IPs map through executable MMAP2 and ELF PT_LOAD records. Vort
IPs bind to linked machine instructions and DWARF inline source maps.
The table divides exclusively by self periods of sized Vort symbols
beginning with `zstd.`. Harness and libzstd periods are tracked separately.

| Sampled source within the Medium sequence executor | Production | Cursor |
| --- | ---: | ---: |
| Whole executor | 75.94% | 74.44% |
| Field reads and FSE indexing | 21.55% | 19.66% |
| Literal and match copy helpers | 13.44% | 15.59% |
| Repeat-offset helpers | 4.98% | 3.36% |
| Unresolved inline source | 21.27% | 22.45% |
| Other mapped source | 14.69% | 13.38% |

The old stock Huffman reservoir accounts for 6.73% of production
Zstd self periods. The new width-9 reservoir accounts for 5.70%
in the cursor run. The direct NCI throughput contrast and the
separate cycle counters are consistent with prioritizing the
Medium executor. Within its mapped code, field reads and FSE
indexing are the largest named source group. The full profile and
its unresolved source bucket remain in the archive.

## Identity and offline replay

The bit-cursor probe SHA256 is
`fd688279ca0221bcaf659f0662f6b556d471f05d61ee320a38bdac1633dbf7e1`.
Exact probes, pinned default-ASM libzstd 1.6.0, input digests, lifecycle
settings and the one-file change from the previous width experiment
are sealed together. Timing uses Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
skylake+pku+sgx, i7-10700K and one codec thread. Replay consumes the
sealed symbol lengths, ELF bytes, raw measurements and profile text.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
