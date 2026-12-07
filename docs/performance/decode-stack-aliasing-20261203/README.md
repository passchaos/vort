# Per-process decode timing modes come from stack-offset 4K aliasing, 2026-12-03

Two same-day 360-row decode matrices each carried a few rows in which exactly
one participant ran 1.3–2x slower for its whole child process while the other
participant matched the other run to the microsecond. This package identifies
the cause, reproduces it deterministically, and records the harness change that
removes it from the matrix. It adopts no codec optimization.

## Observation

| Run | Row | Delayed side | Ratio, delayed run → other run |
| --- | --- | --- | ---: |
| 19:03 matrix | `brotli_dickens_65536_11_cold` | libbrotli reference, 1.70x | 145.2% → 85.3% |
| 19:24 matrix | `zstd_x-ray_1048576_3_cold` | **Vort**, 1.31x | 70.0% → 92.4% |
| 19:24 matrix | `brotli_nci_65536_6_cold` | libbrotli reference, 2.01x | 131.4% → 65.5% |
| 19:24 matrix | `zstd_webster_65536_3_prepared` | libzstd reference, 1.43x | 122.4% → 83.8% |

The delayed side is slow from the first warmup pair and stays slow for all
eight pairs, so the state is fixed before the first decode. Isolated repeats of
the same rows did not reproduce it: 0 hits in 454 children across plain
repeats, memory perturbation between children, pair sequences and two
truncated-harness runs.

## Trigger: the kernel's sub-page stack randomization

| Sweep over `brotli/nci/65536/6` cold, 2 rounds | Children | Clean hits | Rate |
| --- | ---: | ---: | ---: |
| ASLR on | 2,700 | 7, each 1.99–2.00x on the reference | 0.26% |
| ASLR off (`setarch -R`) | 2,000 | 0 | — |

With ASLR on the reference is either 3.47 ms or 6.92 ms per batch with nothing
in between, and Vort is at 1.00x in every hit. Under a 0.26% rate, 2,000 clean
ASLR-off children occur with probability about 0.5%, so the trigger is the
virtual layout rather than physical page placement, which still varies with
ASLR off. Transparent huge pages are not involved (`madvise` mode, system
`AnonHugePages` 0 KiB).

Linux `arch_align_stack()` lowers the initial stack pointer by a random
multiple of 16 bytes within 8 KiB at every exec unless `ADDR_NO_RANDOMIZE` is
set. That is the only sub-page randomization in the layout, and 1/512 = 0.20%
matches the observed rate. Disabling ASLR and padding the environment moves the
initial stack in 16-byte steps, which turns the lottery into a scan:

| Row, ASLR off, 256 offsets | Vort slow offsets | Reference slow offsets |
| --- | --- | --- |
| `brotli/nci/65536/6` cold | none | pad 2064, 1.99x |
| `zstd/x-ray/1048576/3` cold | **pad 928, 1.31x** | pad 3600 and 3616, 1.31x |

Exactly one 16-byte slot out of 256 delays libbrotli on the first row, and one
slot delays Vort's Zstd decoder on the second.

## Mechanism: store-forwarding blocks

Perf counters over 1,200 children per sweep, slow children against the fast
median:

| Event | Slow / fast | Reading |
| --- | ---: | --- |
| instructions | 0.98–1.01x | same work |
| cycles | 1.34–1.35x | real stall, not frequency |
| branches | 1.05–1.06x | kernel and lifetime effects |
| branch-misses | 1.11x | not branch prediction |
| L1-dcache-load-misses, LLC loads and misses | 0.9–1.02x | not data cache |
| dTLB/iTLB walks and STLB hits | 0.94–1.12x | not TLB |
| page-faults | 0.998x | not kernel fault work |
| DSB cycles, MITE cycles, MS switches, machine clears | 0.93–1.09x | not frontend |

At the deterministic offset the picture is unambiguous. On `nci` 64 KiB q6 at
the slow pad, `ld_blocks.store_forward` rises from about 730K to **13.75M
(19x)** while `ld_blocks.no_sr` and `ld_blocks_partial.address_alias` stay in
their normal range. A hot load whose address agrees with a pending store in the
low 12 bits cannot be proven disjoint, so it waits for the store to commit on
every iteration. A normal child makes 55 `mmap`, 9 `munmap` and 8 `brk` calls
for 200 decodes, so no per-decode syscall is involved, and injecting `brk`
failures with strace does not reproduce the mode.

## Vort's own slot

`perf record -e ld_blocks.store_forward` on `x-ray` 1 MiB L3 at the slow pad
puts **95.69%** of samples in `zstd.tryDecodeAllFseSplitWideHuffmanSequences`
(probe `c89e8c39…`, symbol at `0x1165b69`). The sampled offsets `+0x322`,
`+0x336`, `+0x347` and `+0x354` sit one to three instructions after two loads
in the bit-reader refill:

```asm
+0x32c  mov  r15, [rbp-0xa0]         ; buffer pointer reloaded from the stack
+0x339  shlx r11, [r15+r14*1-8], r11 ; 8-byte window read
+0x340  mov  [rbp-0x90], r10         ; bit position stored back
```

`decodeAllFseSplitHuffmanSequences` keeps a literal buffer, three FSE states,
the reverse bit reader and the output cursor live at once, and the compiler
spills the bit reader's buffer pointer to the stack and reloads it every
iteration. When that slot's page offset meets a store the loop issues every
iteration, the reload blocks each time. Under ASLR about one process in 256
decodes this input 31% slower for its whole life. This is a Vort
robustness cliff, not a reference artifact, and it is **not fixed** here; the
deterministic reproduction above is the starting point for the fix.

### What the first fix attempt ruled out

Hoisting `state.repeated_offsets` into a loop-local regressed the fast mode
from 24.58 ms to 32.45 ms on `x-ray` 1 MiB L3 and left two slow offsets.
`updateRepeatedOffsets` is a non-inline function taking `*[3]usize`, so the
local's address escapes, the array lives on the stack and is reloaded every
iteration. The change was reverted and the rebuilt probe is byte-identical to
the archived one.

At the deterministic slow offset (pad 928, ASLR off) gdb places the hot frame
at `rbp = 0x7ffffffd6f90`, so the reader slot `[rbp-0xa0]` sits at
`0x7ffffffd6ef0`, page offset `0xef0`. `state` is `0x7ffffffe7f48`, on the
caller's stack rather than the heap, and `&state->repeated_offsets` is
`0x7ffffffe7f80`, page offset `0xf80`: 144 bytes from the reader slot's page
offset, outside any aliasing window. Hardware watchpoints on the twelve stack
addresses that share page offset `0xef0` never fire inside the sequence loop;
they fire only in literal parsing before it and in the harness after it. The
partner store is therefore neither the rep-code store nor any stack store at
that page offset, and it is still unidentified. The secondary sample site
`+0x785` is the match copy's overlapping 16-byte load/store pair, which is
data-dependent and present in both modes.

The next attempt should capture the store buffer at the stalled load, for
example by single-stepping one iteration at the slow pad and comparing every
store's page offset with `0xef0`, or restructure the reverse bit reader so its
buffer pointer never lives on the stack.

PEBS load/store sampling (`perf mem record`, which shifts the child environment
by 208 bytes, so the Vort slow pad is 720 and the reference's are 3392 and
3408) does not resolve it either. At the slow pad the hottest stack stores are
the slots at `[rbp-0x50]` and `[rbp-0x70]`, and the loads from `[rbp-0x58]`,
`[rbp-0x50]` and `[rbp-0x68]` with latency of 30 cycles or more appear 27, 18
and 10 times against 0, 5 and 10 at the adjacent fast pad. No decode-loop
store in another page carries the reader slot's page offset, and PEBS reports
no blocked-load reason. The loop also stores the whole 16-byte reader through a
pointer register, which a search for `[rbp-0xa0]` stores misses.

## Harness change

Commit `801a4995` runs every matrix row in three fresh children and keeps the
child with the smallest combined batch time, because the mode only ever delays
a side. All children are archived with their totals and the selection is
recorded and re-verified offline. Three slow children in one row would be
needed to defeat it: 2e-8 per row at 0.26%, and 5e-7 at the highest rate seen
here (two bad slots on one input). The
[three-child baseline](../modern-decode-refresh-20261203-children/README.md)
is the first matrix measured this way.

## Reproduction

The scripts need `PYTHONPATH=tools/decode` from the measured revision, the
manifest of any epoch, and the archived probe. `perf` shifts the child
environment by 112 bytes, so a pad found by `padscan.py` maps to pad − 112
under `padperf.py`.

```sh
# Rate under ASLR, then with ASLR off
python3 sweep.py MANIFEST PROBE brotli/nci/65536/6@cold 2000
python3 sweep.py MANIFEST PROBE brotli/nci/65536/6@cold 2000 --no-aslr
# Deterministic offset scan, both participants
python3 padscan.py MANIFEST PROBE zstd/x-ray/1048576/3@cold 16 2
# Store-forwarding counters at fixed offsets (perf-shifted pads)
python3 padperf.py MANIFEST PROBE brotli/nci/65536/6@cold \
  ld_blocks_partial.address_alias,ld_blocks.no_sr,ld_blocks.store_forward,cycles,instructions \
  0 1936 1952 1968
# Counter signature of naturally drawn slow children
python3 perfsweep.py MANIFEST PROBE brotli/nci/65536/6@cold 1200 --rounds 20
```

Host: Intel i7-10700K, Linux 6.8.0-79-generic, `randomize_va_space=2`,
children pinned to logical CPU 15, Zig 0.16.0 ReleaseFast probe
`c89e8c39ca9f539bfb3204ad36eef38c626462a8c081e69274a4f572b911ddd5`,
libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0 from the
[original epoch](../modern-decode-current-20261111/README.md).
