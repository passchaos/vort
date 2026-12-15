# Native-width tables for staged four-stream Zstd X1

The narrow-table candidate reaches **1.006848x** on SAO full L3 cold
and **1.014360x** prepared. The two-row GM is **1.010597x**, with
conditional 95% interval **[1.001684, 1.019217]**. All five controls
reach 0.98x. The target GM is below 1.03x and both SAO conditions
are below the 1.20x repair gate. The candidate stays experimental.

Both roles include the outlined Medium candidate at `5222512`.
Its full-library gate was still running when this screen completed.
Only the narrow-table patch differs between the two roles.

| Frozen condition | Narrow / baseline | Baseline / libzstd | Narrow / libzstd |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.006848 | 0.656625 | 0.670928 |
| SAO full L3 prepared | 1.014360 | 0.654210 | 0.667569 |
| Dickens 1 MiB L3 prepared | 1.002242 | 0.855436 | 0.861108 |
| Mozilla full L3 prepared | 1.003247 | 0.785674 | 0.793341 |
| NCI 64 KiB L19 cold | 1.008979 | 0.762659 | 0.766812 |
| X-ray 64 KiB L3 prepared | 1.002940 | 0.883299 | 0.897076 |
| XML 64 KiB L19 cold | 1.004633 | 0.789658 | 0.794782 |

The screen retains **20 windows and 120 child captures**, with six
windows rejected by the SMT rule. All 14 qualified windows replay.
The process-isolation receipt records the six paused gate processes
and their original start times. All six resumed after timing.

## Isolation

The candidate builds CompleteTable(9) or CompleteTable(10) directly for
private staged four-stream X1 literals in Dense, Wide and Generic on
x86-64. The existing X2 admission precedes this choice. Other callers
and widths use CompleteTable(11). The narrow tables use the stock
five-symbol reservoir and checked suffix semantics. No cursor variant
or sequence overlay is part of the patch. The earlier cursor study
includes `generic_bulk` and `wildcopy_sequence` in its throughput
comparison against stock. Its matched cursor/width contrast measures
the cursor change on that shared experimental source stack.

SAO uses 228 width-9 and 76 width-10 builds in each decode. Building
these 304 tables uses 194,560 entries instead of 622,592. The two
width-11 blocks add 4,096 entries in both roles. The difference is
428,032 slots or 856,064 bytes of table materialization per decode.
This is a count of populated table slots. The archived f49 profile
attributes 1.8192% cold and 1.9373% prepared of Vort DSO self periods
to the Complete11 builder.

## Correctness and linked routes

ReleaseSafe passes 13/13 focused tests. The paired decoder contract
checks every full-table lookup slot for each test tree against its narrow equivalent,
successful literal bytes, truncation and corruption errors, backing
bytes after errors, destination guards and unchanged streams.
The ReleaseFast probe builds in 11/11 steps and passes all 144 frozen
public wire and lifecycle conditions.

| Condition | Width-9 builds per decode | Width-10 builds per decode |
| --- | ---: | ---: |
| SAO full L3 cold | 228 | 76 |
| SAO full L3 prepared | 228 | 76 |
| X-ray 64 KiB L3 prepared | 0 | 1 |
| XML 64 KiB L19 cold | 1 | 0 |

The GDB runs set breakpoints at the two linked table builders and run
two measured decodes per codec. Prepared adds one priming decode.
The archive includes the initial discarded invocation whose GDB run
redirection reset the decoder arguments, and the corrected counts.
Debugger measurements are separate from throughput.

## Measurement

The comparison uses Zig 0.16.0 ReleaseFast, x86_64-linux-gnu with
skylake+pku+sgx, i7-10700K and one codec thread. Both Vort images
and default-ASM libzstd 1.6.0 decode the same frozen wires. Cold
uses caller-buffer one-shot APIs and prepared reuses contexts.
Each attempted window alternates three fresh child processes per
role. Children record two warmup and six timed native/reference
pairs. The least elapsed combined time selects each role's child.
The first window with at most 1% SMT sibling activity qualifies.
The reversed second pass selects a separate physical core.
Every qualified row contributes through its two-window geometric mean.
Intervals condition on selected windows and children.

## Offline replay

The archive includes the exact two probe images and pinned libzstd,
the source patch, route measurements, public decode receipts and
all timed children. Each raw member is covered by the internal
checksum list.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /dev/shm/vort-native-width-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/native_width.py" replay
```
