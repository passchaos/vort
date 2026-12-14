# Native Zstd and libzstd: separate PMU diagnostics

The saved counts identify extra executed instructions as a material remaining
gap. Dickens has almost the same IPC in the branches draw, with about 15.43%
more instructions and 15.51% more cycles per output byte. SAO has about 37.76%
more instructions, 86.37% more branches and 90.44% more branch misses. These
are diagnostics from separate draws with different wrappers and validation
placement; they are not an adoption benchmark or a causal cost allocation.

## Measured counters

Each API/event group has three independent children and eighteen measured
batches. Every batch performs twenty complete public API decodes. Values
are medians over all eighteen batches; IPC is the median per-batch ratio.

| Workload / group | Metric | Vort | libzstd | Vort / libzstd |
| --- | --- | ---: | ---: | ---: |
| SAO full L3 cold / branches | cycles / byte | 6.934995206 | 4.688610757 | 1.479115 |
| SAO full L3 cold / branches | instructions / byte | 19.420345324 | 14.097348073 | 1.377589 |
| SAO full L3 cold / branches | branches / byte | 2.157280103 | 1.157519746 | 1.863709 |
| SAO full L3 cold / branches | IPC | 2.800340166 | 3.006721786 | 0.931360 |
| SAO full L3 cold / branch-misses | cycles / byte | 6.945403102 | 4.685515287 | 1.482314 |
| SAO full L3 cold / branch-misses | instructions / byte | 19.420046825 | 14.097348094 | 1.377567 |
| SAO full L3 cold / branch-misses | branch-misses / byte | 0.053036713 | 0.027849488 | 1.904405 |
| SAO full L3 cold / branch-misses | IPC | 2.796100758 | 3.008708197 | 0.929336 |
| Dickens 1 MiB L3 reused / branches | cycles / byte | 4.680043745 | 4.051484489 | 1.155143 |
| Dickens 1 MiB L3 reused / branches | instructions / byte | 16.913844109 | 14.653385067 | 1.154262 |
| Dickens 1 MiB L3 reused / branches | branches / byte | 2.187479544 | 1.926084995 | 1.135713 |
| Dickens 1 MiB L3 reused / branches | IPC | 3.614035549 | 3.616794539 | 0.999237 |
| Dickens 1 MiB L3 reused / branch-misses | cycles / byte | 4.676414275 | 4.070995450 | 1.148715 |
| Dickens 1 MiB L3 reused / branch-misses | instructions / byte | 16.913844109 | 14.653385091 | 1.154262 |
| Dickens 1 MiB L3 reused / branch-misses | branch-misses / byte | 0.004065824 | 0.003135610 | 1.296661 |
| Dickens 1 MiB L3 reused / branch-misses | IPC | 3.616840425 | 3.599460979 | 1.004828 |

Branches and branch-misses are different event groups collected in different
children. Their values must not be combined into one observed batch. The
cycle comparison does not remove cache-placement or wrapper differences.

## Relation to the whole matrix

The [completed count-low matrix](../zstd-native-count-low-full-20261214/README.md)
contains 144 selected matched rows. Its unmodified baseline is the same
production source as this native probe and current main at capture. Computing
the geometric mean of `final.selected[*].baseline_over_libzstd` gives
`0.8451063356553425x` overall, `0.8342711846249932x` for the 72 cold rows and
`0.8560822089112873x` for the 72 reused rows. SAO full L3 is
`0.6802771537017128x` cold and `0.6708653456293028x` reused. These are the
existing full-matrix baseline observations, not a new ranking from PMU.

The count-low candidate remains unadopted at +1.234262% overall. Its
`0.8533978707766796x` reference ratio must not be quoted as current main.
Batch8, compact records and Source alignment changes also remain unadopted.
No production source change is included in this package.

## Lifecycle, identity and boundaries

Native cold is `decodeFrameInto`; reference cold is `ZSTD_decompress`.
Native reused is `NativeFrameDecoder.decodeIntoSlice`; reference reused is
`ZSTD_decompressDCtx` with one retained context. Context creation and priming
are outside counted batches. Both use the identical frozen Silesia plaintext
and L3 wire hashes and 64-byte guards listed in [metadata.json](metadata.json).

The native probe is from `8e9f46beab8d882ebae7aa49990653bcabe65f70`, SHA256
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`.
The capture records main `d2f7739` and terminal exit 0 for the exact Git
comparison of `src`, `tools`, `build.zig` and `build.zig.zon` to that baseline.
The probe reports Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu`,
`skylake+pku+sgx`, one codec thread and Intel i7-10700K. The existing frozen
manifest records Linux, intel_pstate, powersave and enabled turbo.

Pinned libzstd 1.6.0 revision is `01b7154f1172432f8abe9b3bb9909e14a1176b7d`,
GCC 11.4.0, `-O3 -DNDEBUG -march=skylake`, SHA256
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.
The exact public header SHA256 is
`17d279cd45a6881e87eb1801e08d2d29be200ff47811a1ff3168947cad2029bd`.
The minimal C helper checks its linked library path/hash/runtime version and
has a final `-Wall -Wextra -Werror` compile with exit 0 and empty stderr.
Original warning-producing compilation and self-test receipts are preserved
under `reference/compile-attempt-1/` in the archive.

Both groups attach to the opening thread (`pid=0`, `cpu=-1`), do not inherit,
exclude kernel/hypervisor and open disabled. Hardware events are cycles,
instructions and either branches or branch-misses. The exact GROUP + ID +
enabled/running read format is 15: three events, nine words. All reads retain
raw words/IDs and require positive core counts, strictly enabled==running,
and advancing cumulative FD-lifetime enabled time. RESET only clears counts.
There is no scaling or replacement after failure. The C reads also retain
the raw 72 bytes. A 72-byte read detects short reads; it is not an arbitrary
overlong-payload test.

Each implementation has twelve terminal children, 24 warmup and 72 measured
PMU batches: 1,920 counted public decodes per implementation. Native reports
also contain uncounted reference timings from their alternating pairs.
The original native reports retain `reference_counted=false`. The C NDJSON
reports are separate reference-only records; they do not add fields to or
reinterpret the original native reports. All batches verify output counts,
full plaintext, guards and unchanged input/wire. This lane does not measure
exact compressed-input consumption, allocation counts, requested heap or RSS.

## Comparison limits and next decision

- Both opening/codec threads use CPU 11. Native fills and validates buffers
  on CPU 11; C does memset, SHA and full validation on CPU 0, then returns to
  CPU 11. This changes cache placement between batches.
- C and Zig have different loop/control code. C also tracks decoded/produced
  totals and calls a loop function. Direct linked/PLT calls differ from the
  native runtime reference function pointer.
- C reference-only batches do not alternate Vort/reference participants.
- Counters include loop/count/mix bookkeeping and small userspace ioctl
  return/entry overhead. IO, clocks and full validation are outside counters.
  Elapsed times include boundary control and are not acceptance timings.

The [earlier native profile](../zstd-native-cpu-diagnosis-20261214/README.md)
locates sequence fields, short-match source loads and Huffman consumption.
The new counts do not assign the extra instructions to those individual
operations. libzstd and Vort both use subfield FSE loads on x86; treating all
subfield loads as avoidable work would misdescribe the reference.
Existing negative grouped, batch, repcode and word-cache experiments remain
constraints on the next experiment.

A read-only comparison found one smaller dependency difference: libzstd
uses the standard LL base to test zero literals in its repeat-offset
selector, while Vort dense/wide use the computed base+extra length. The
standard zero base has zero extra width, so these predicates agree after
parsing. This is a dependency hypothesis, with no established instruction
reduction or end-to-end gain; it may increase register lifetime. It does
not justify a production merge or another full matrix by itself. Further
work should remove measured executed work while preserving exact errors,
partial output and guards, then pass the original whole-matrix gates.

## Standalone replay

[raw.tar.xz](raw.tar.xz) contains 141 regular files with an internal SHA256
inventory: all native/reference reports, commands, exits, sampler states,
original frozen manifests, C sources/header, compile/self-test receipts and
independent reference verification. Binaries and libraries are excluded.
The original reference `verify.py` needs its historical binary; the package
replayer instead validates its preserved source/identity and raw records
without invoking that original program or a codec.

```sh
cd docs/performance/decode/zstd-native-reference-pmu-gap-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check summary.json
taskset -c 0 python3 -I replay.py raw.tar.xz --self-test
```

Replay validates all 24 children, both warmups and all measured records,
raw counter/ID/time binding, commands, lifecycle/fixture identities and
validation scopes, then recomputes every saved median and diagnostic ratio.
The self-test rejects twelve counter/ID/time and seven missing-record,
validation, scope and source-equivalence mutations. Replay needs
no historical checkout, corpus, decoder, library, perf access or binary.
It verifies saved evidence; it does not independently observe the PMU,
rerun decompression or establish causal performance leadership.
