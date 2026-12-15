# Same-layout controls for prepared Zstd Medium

The [current-source confirmation](../zstd-medium-packed-short-copy-20261216/README.md)
completed 144 rows and found four below the 0.98x control floor. Three
made no calls to the new Medium dispatcher or executor. This diagnostic
uses the exact rebuilt production and outlined candidate images from
that campaign. Two more executable images vary the candidate's
behavior at its original addresses.

## Controlled code and exact dispatch

The baseline SHA256 starts 46425d05. The outlined image starts
562f0cab. The prepared-disabled control changes one byte at 0x12c0c2c,
making the existing jump to the legacy Medium path unconditional.
The short-copy-disabled control changes the immediate from 49 to 17
in the compare at 0x12c2555. The preceding compare already directs
lengths below 17 to the one-vector path. The two- and three-vector block
becomes unreachable, and the original long loop handles those matches.
Each modified file has the original size, program load ranges, symbols
and all other bytes.

Both controls pass **144/144 public wire/lifecycle checks** for exact
bytes, size, input and guards. Debugger counts bind to the actual
dispatcher, kernel and first short-copy load in the same linked binary.
An initial debugger receipt used the earlier build's kernel address.
That receipt and the corrected symbol-checked runs are archived.

| Wire per decode | Image | Dispatcher | Prepared kernel | 17–48 byte copies |
| --- | --- | ---: | ---: | ---: |
| MR full L19 cold | Combined | 49 | 26 | 3,077 |
| MR full L19 cold | Prepared path disabled | 49 | 0 | 0 |
| MR full L19 cold | Short copy disabled | 49 | 26 | 0 |
| NCI 64 KiB L19 cold | Combined | 1 | 1 | 605 |
| NCI 64 KiB L19 cold | Prepared path disabled | 1 | 0 | 0 |
| NCI 64 KiB L19 cold | Short copy disabled | 1 | 1 | 0 |

## Four-role matched throughput

For each input, four balanced role orders put all roles in each
position once and include all ordered adjacent role pairs. Within
each role/order, three fresh child processes record two warmups
and six Vort/reference pairs. Lowest combined elapsed time selects
the child for each role. First CPU with ≤1% sibling activity qualifies
in order 11, 2, 13, 4, 6. The diagnostics retain ten windows and
480 children, with four rejected SMT windows.

| Frozen condition | Combined / baseline | Disabled prepared / baseline | Disabled short / baseline | Combined / disabled prepared | Combined / disabled short |
| --- | ---: | ---: | ---: | ---: | ---: |
| mr full 19 cold | 0.996751 | 0.995723 | 0.990974 | 1.001032 | 1.005830 |
| nci 65536 3 cold | 0.992252 | 0.993586 | 0.996367 | 0.998658 | 0.995870 |
| webster 65536 3 prepared | 0.995248 | 0.993753 | 0.993401 | 1.001504 | 1.001859 |
| x-ray full 3 prepared | 0.993583 | 1.003445 | 0.997822 | 0.990172 | 0.995752 |
| nci 65536 19 cold | 1.203329 | 0.987891 | 1.169462 | 1.218079 | 1.028960 |
| nci 65536 19 prepared | 1.224597 | 0.980111 | 1.174121 | 1.249447 | 1.042990 |

MR's conditional 95% interval for combined/disabled prepared is
**[0.992923, 1.012190]**. The 2,000 resamples condition on
qualified windows and selected draws.

The outlined candidate ranks between **0.992252x and 0.996751x**
baseline on the four prior below-floor rows. The six-row measurement
uses its own balanced windows. The earlier complete matrix and its
adoption decision stand as measured.

## Independent decode counters

The PMU comparison keeps 11 windows, with five SMT rejections and
two eligible cores for each condition. Selected event groups have
equal enabled and running times. Counts describe complete Vort
decode batches per output byte.

- On MR, enabling prepared Medium changes cycles by −0.16% to
  −0.09% and instructions by about −0.22% against the same-layout
  disabled-prepared image.
- On NCI L3, combined and baseline instructions differ by about
  +0.0003% and branches by +0.0021%. Cycles rise by 0.64–1.66%.
- On NCI L19 cold, enabling short copies cuts instructions 3.76%
  against the same-layout disabled-short image. The cycle delta
  is −3.49% on CPU2 and +5.67% on CPU4. The qualified throughput
  screen uses CPU13.

## Linked hotspots

The separate 997 Hz user-cycle captures qualify on CPU11 at the
same fixed SMT cap. They sample the original MR cold wire with
64 iterations per paired batch and the NCI L3 cold wire with 12,000.
Each measurement uses two warmup pairs and six measured pairs.
Raw MMAP2 and sample IPs map through executable ELF segments;
Vort samples bind to instruction bytes and DWARF inline positions.

In MR, the Dense executor holds 76.58% of sized Zstd-symbol self
periods in the combined image and 78.42% with prepared disabled.
The prepared executor holds 2.18% of combined Zstd self periods.
The legacy Medium executor contributes 1.47% there, and 3.72% in the
disabled-prepared image. The separate profiles retain 9,179 and
9,206 process samples, including the co-run reference.

On NCI L3, Dense again accounts for just over 77% of Zstd self
periods. Its 2,204-byte body moves from 0x12b88c0 to 0x12b8ac0.
All instruction starts match. Its ten differing instructions are
two relative calls to the same named destinations and eight LEAs
of the same absolute data addresses. The 2,919-byte Huffman
reservoir also moves 512 bytes and has identical machine bytes.
The two NCI process profiles retain 3,985 and 4,053 samples.
The comparisons quantify relocation and timing variability;
causal attribution of cycle changes remains open.

Freeze an independent 144-row confirmation with more than one
eligible window per row and a declared aggregation rule. Retain
the preceding low rows and the diagnostic windows as separate evidence.

## Identity and replay

The four exact executable images, libzstd 1.6.0 with upstream default
ASM, frozen input identities, commands, byte bounds and all child
reports are sealed together. Timing uses Zig 0.16.0 ReleaseFast,
x86_64-linux-gnu skylake+pku+sgx, i7-10700K and one codec thread.
Replay recomputes the one-byte patches, exact routes, timing
selection, counter groups, cycle attribution and linked functions.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/verify.py"
```
