# Zstd packed Medium scalar-repeat screen, 2026-12-15

Using three scalar repeat-offset fields reaches **1.126527x** current Vort
and **0.949434x** the original packed Medium executable on the two qualified
NCI targets. The direct same-window interval against packed is
**[0.946232, 0.952892]**. Both NCI gains remain below the declared 20%
per-target gate; the candidate stays outside production.

| Scenario | Scalar / current | Packed / current | Scalar / packed |
| --- | ---: | ---: | ---: |
| nci 65536 19 cold | 1.126422x | 1.184490x | 0.950976x |
| nci 65536 19 prepared | 1.126633x | 1.188563x | 0.947895x |
| sao full 3 cold | 1.001254x | 1.003894x | 0.997370x |
| sao full 3 prepared | unqualified | unqualified | unqualified |
| dickens 1048576 3 prepared | 1.001984x | 1.000209x | 1.001775x |
| mozilla full 3 prepared | 1.002962x | 1.001841x | 1.001119x |
| x-ray 65536 3 prepared | 1.002627x | 0.995671x | 1.006986x |
| xml 65536 19 cold | 0.997369x | 1.001000x | 0.996373x |

## Representation and correctness

The candidate starts from the original packed patch. A private module keeps
`rep0`, `rep1`, `rep2` as scalar fields, updates/selects them directly and
materializes an array at initialization and publication. An ordinary defer
publishes offset mutations on every success/error return; successful frame
retention reads the local scalar state before defer. The original resolver
and complete-buffer reference decoder remain the correctness oracles.

The scalar kernel is **3,224 bytes / 753 instructions**, versus packed
**2,920 / 680**. The local-array experiment's byte-vector fragments are
absent: `vp*` and `vmovd/vmovq/vmovdqa` total zero bytes in the scalar kernel.
Its stack reservation is `0x3178`, 32 bytes above packed. This is generated
code evidence; it is not an end-to-end speed or stack high-water claim.

ReleaseSafe native contracts passed **16/16 tests, 5/5 steps**. They include
11 starting repcode arrays and 24 operations, both independently and in
sequence, plus **64 x 512 deterministic state-evolution steps** comparing
exact return values/errors and offsets against the original resolver.
A separate x86-linux-gnu ReleaseSafe invocation passed **13/13 tests, 5/5
steps**, covering the checked narrow-usize overflow branch. The one-sequence
zero-rep1 InvalidMatch case checks mutation `{16,0,8} -> {0,16,8}` while
preserving reader/FSE/remaining/frame and output progress.

ReleaseFast probe build passed **11/11 steps**; all **144** original
wire/lifecycle checks passed decoded bytes, input preservation and destination
guards. Separate debugger runs observed two scalar Medium calls for NCI cold,
three for NCI prepared and zero for XML cold. No candidate full-library or
full performance matrix gate was run after target rejection.

## Partial controls and replay

The screen ended with **exit 2** after retaining **15 windows / 810 child
reports**. Seven scenarios qualified. SAO full L3 prepared exhausted all five
declared CPUs without sibling activity <=1%; all five raw windows remain
preserved. The overall control geometric mean and complete-control floor are
**unproven**. Replay reports `performance_complete=false` and leaves the
control geometric mean null. No full-control acceptance claim is made.
The two target rows both have qualified windows and independently fail the
20% criterion, so further qualification is unnecessary to reject this
candidate. The remaining raw control samples are still fully replayed.

Each window uses all six permutations of current, packed and scalar,
three fresh children per role/order and two warmup plus six measured pairs.
CPU selection is the first eligible window from `11,2,13,4,6`; selection
never depends on speed. The full-gate compiler tree was suspended during
timing and resumed after terminal exit. Point estimates use selected child
medians; intervals use paired-log statistics conditional on observed
windows/children and omit corpus/ASLR selection uncertainty.

Co-timed current/packed/scalar throughput relative to default-ASM libzstd is
**0.629870/0.748008/0.715883x** NCI cold and
**0.741185/0.885280/0.839539x** prepared. These qualified diagnostic targets
continue to show a reference gap and cannot establish whole-corpus leadership.

Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu `skylake+pku+sgx`,
i7-10700K, caller-owned output and one codec thread match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The original 72 wires, libzstd 1.6.0 default ASM, upstream
`01b7154f1172432f8abe9b3bb9909e14a1176b7d` and reference SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b` remain
unchanged. Peak memory and RSS are outside this screen.

```sh
cd docs/performance/decode/zstd-medium-scalar-repcodes-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

Replay validates six source fingerprints, both generated kernels, exact-entry
observations, native/narrow exits, all 144 byte checks and every raw window.
The next round targets duplicate large Huffman table preparation;
[the bounded audit](next-audit.md) separates current path observations from
missing end-to-end evidence and explicit workspace limits.
