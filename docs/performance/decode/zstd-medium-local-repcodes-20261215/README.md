# Zstd packed Medium local-repeat regression, 2026-12-15

Keeping the three repeat offsets in a local array reaches **0.911601x**
current Vort and **0.769439x** the original packed Medium executable on
the two NCI targets. The direct same-window interval against packed is
**[0.767592, 0.770423]**. The candidate stays outside production.

| Scenario | Local array / current | Packed / current | Local array / packed |
| --- | ---: | ---: | ---: |
| nci 65536 19 cold | 0.925347x | 1.181999x | 0.782866x |
| nci 65536 19 prepared | 0.898060x | 1.187529x | 0.756242x |
| sao full 3 cold | 0.986627x | 0.997083x | 0.989514x |
| sao full 3 prepared | 1.009158x | 1.000923x | 1.008227x |
| dickens 1048576 3 prepared | 1.003973x | 1.000490x | 1.003482x |
| mozilla full 3 prepared | 0.989598x | 1.006876x | 0.982840x |
| x-ray 65536 3 prepared | 1.004306x | 1.004879x | 0.999431x |
| xml 65536 19 cold | 0.991787x | 0.993230x | 0.998547x |

The candidate starts from the original packed patch, keeps
`state.repeated_offsets` in a local `[3]usize` and publishes it with a
regular defer on every success/error return. Successful frame retention
publishes the local array before that defer. Errors retain offset mutations
made before a failing resolver or copy, matching the unchanged reference.
The packed patch SHA256 remains
`eb29112280efbb5f4c00203dea21f9750924f93260580c9618421b1333075201`.

## Generated code and correctness

The actual generated kernel grows from **2,920 to 5,724 bytes**, and from
680 to 1,169 instructions. Its front end splits the first two offsets into
eight XMM byte fragments. A direct-offset update that takes six instructions
in packed expands to 58, reconstructing a usize with extract/shift/or and
splitting the new value with byte inserts. The existing ungrouped reader
call spills and reloads eight XMM values. Offset publication at success and
error exits also reconstructs bytes; the final State write has a shared exit.
Both kernels retain ten calls, including nine memcpy and one ungrouped reader.

The exact assembly and source are preserved. Counting `vp*` plus
`vmovd/vmovq/vmovdqa` instruction bytes gives **7 / 2,015 bytes** for
packed/local; `movzbl/movzwl/shl/shr/or` gives **231 / 709**.
Stack reservation increases from `0x3158` to `0x3208` (176 bytes).
These describe generated code, and do not substitute for timing or RSS.

ReleaseSafe Medium contracts passed **15/15 tests, 5/5 steps**, and
ReleaseFast probe build passed **11/11 steps**. All **144** original
wire/lifecycle checks passed decoded bytes, input preservation and destination
guards. A new one-sequence case sets repcodes to `{16,0,8}`, selects zero
rep1, and requires InvalidMatch with repcodes `{0,16,8}`, written=32 and
unchanged reader/FSE/remaining/frame across continuation and retention modes.
Separate exact-entry debugger runs observed two Medium calls for NCI cold,
three for NCI prepared and zero for XML cold. Candidate full-library and
cross-platform gates were not run after its performance rejection.

## Epochs and reproduction

The first screen ended with **exit 2**, with seven qualified scenarios and
no eligible NCI prepared window among all five declared CPUs. A second
screen measured only that missing scenario, keeping its first rejected CPU11
window and qualifying CPU2. The original result and all rejected windows
remain intact. The combined result contains **20 windows / 1,080 children**,
eight qualified scenarios and twelve rejected windows.

Each window uses all six permutations of current, packed and local-array,
three fresh children per role/order and two warmup plus six measured pairs.
The first CPU with sibling activity <=1% from `11,2,13,4,6` qualifies.
The compiler tree was suspended for each timing epoch and resumed on exit.
Replay verifies both epochs and derives combined statistics from selected
children; it never selects a window by speed.

Point estimates use selected child medians. Intervals use the paired-log
statistic and condition on observed windows/children; they omit corpus and
ASLR selection uncertainty. All six controls stay above 0.98x current Vort.
The original 1.20x each-target, 1.03x target mean with confidence excluding
parity, complete 144-row performance and portability gates remain in place.

Co-timed current/packed/local throughput relative to default-ASM libzstd is
**0.634721/0.752312/0.589027x** NCI cold and
**0.746536/0.885001/0.669052x** prepared.
This eight-scenario screen cannot establish whole-corpus leadership.

Zig 0.16.0 LLVM ReleaseFast, x86_64-linux-gnu `skylake+pku+sgx`,
i7-10700K, caller-owned output and one codec thread match the
[144-row baseline](../zstd-default-asm-baseline-20261215/README.md).
The reference is default-ASM libzstd 1.6.0, upstream
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.
Peak codec memory and RSS remain outside the screen.

```sh
cd docs/performance/decode/zstd-medium-local-repcodes-20261215
sha256sum -c SHA256SUMS
python3 -B replay.py
```

The next independent candidate uses three scalar fields and performs scalar
selector/update operations, materializing an array at initialization and
publication. It preserves the reference as its state/error oracle.
