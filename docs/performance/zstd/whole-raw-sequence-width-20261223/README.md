# Zstd whole-frame sequence field widths

The raw-literal executor in Vort spent 72.76% of its library cycle samples processing sequences on a 1 MiB Mozilla L19 slice. On that wire, checking the FSE table entries once per block removed 11,223 individual width comparisons, yet the complete public operation retired **1.98% more instructions**. The experiment stopped at the hardware-counter screen. [Whole-frame profiles and matched library results](../go-whole-frame-study-20261223/README.md)

| Input | Blocks using the proven path / all raw all-FSE blocks | Change in retired instructions per decode |
| --- | ---: | ---: |
| Mozilla 1 MiB slice, L19 | 14 / 16 | +1.98% |
| Samba 2 MiB slice, L19 | 14 / 15 | +1.03% |
| x-ray 1 MiB, L19 | 6 / 6 | −0.86% |
| x-ray full, L19 | 24 / 24 | −0.79% |

Klauspost/compress v1.21.0 dispatches its assembly sequence decoder using a bound computed from maximum extra widths and table logs. The Vort candidate instead reused its existing, tighter sum of the three per-table maxima of extra bits plus state bits. Computing this bound for Mozilla visited 8,064 entries per frame. It reduced instructions on the denser x-ray blocks. The checked reader, the 64-bit physical input requirement and final sequence handling were preserved. Debugger observations counted actual entries into each specialization. The four compiled specializations for proven widths all lost the width comparison. [Go dispatch](https://github.com/klauspost/compress/blob/b2f84ef9461aa8e944dfe8c6a9d6494a419de451/zstd/seqdec_asm.go#L168-L169) · [Measured patch](candidate.patch.gz)

The baseline source tree is 241bd493b54fc6569820b19b596417d0230bb8d0. Measurements used the retained NativeFrameDecoder.decodeIntoSlice API with a caller-owned output buffer on an Intel Core i7-10700K, Zig 0.16.0 ReleaseFast, target skylake+pku+sgx, one decoding thread on CPU 2. Four paired-order child visits per condition covered 14 conditions and 280 measured frames. Each decode compared the complete plaintext and guard regions. A separate set of 150 calls per version checked valid and malformed frames, bounded output, and allocation events. The directed ReleaseSafe suite passed 15/15. [Per-input hardware counters](rows.csv)

Run `python3 -B verify.py` to recover the original archive and independently recompute table bounds, measurements, code-path observations and failure contracts. Add `--restore /absolute/empty/directory` to retain all originals, including the six actual program images, original source view, disassembly, fixtures' identities, public-call observations and producer commands. The complete acquisition notes are in the restored README.
