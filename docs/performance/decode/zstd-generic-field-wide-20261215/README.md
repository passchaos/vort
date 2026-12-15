# Generic bounded per-field reads, 2026-12-15/16

Bounded 64-bit field reads under the explicit Generic Spec/State boundary
reach **1.050424x** current Vort on four frozen targets, conditional CI95
**[1.048210, 1.052673]**. Directly against the prior object-boundary probe,
they reach **1.036289x**, CI95 **[1.034984, 1.039530]**. SAO cold/prepared
reach **1.092846x / 1.109296x** current Vort, below the required 1.20x cliff
repair threshold. Controls reach **0.998718x**, with every row above 0.98x.
The decision is **REJECT_TARGET_GAIN**; production remains unchanged.

| Frozen public call | Field/current | Object/current | Field/object | Field/libzstd |
| --- | ---: | ---: | ---: | ---: |
| SAO full L3 cold | 1.092846 | 1.026286 | 1.064856 | 0.723518 |
| SAO full L3 prepared | 1.109296 | 1.031517 | 1.075402 | 0.727364 |
| Dickens 1 MiB L3 prepared | 0.999109 | 0.997531 | 1.001582 | 0.857214 |
| Mozilla full L3 prepared | 1.005170 | 0.999689 | 1.005483 | 0.791627 |
| NCI 64 KiB L19 cold | 0.991055 | 1.001776 | 0.989298 | 0.632903 |
| X-ray 64 KiB L3 prepared | 1.001814 | 0.994338 | 1.007519 | 0.889778 |
| XML 64 KiB L19 cold | 1.003331 | 1.001529 | 1.001800 | 0.787125 |

The three contrasts come from the same windows. Historical gains are not
multiplied. The libzstd ratios use each role's selected native/reference
child reports and do not establish industry parity or leadership.

## Actual work and implementation

The baseline `readModeSequence` already inlines its six source-level reader
operations. Its original SAO self-period samples attribute 28.23%/27.91%
to OF extras and 43.36%/40.05% to the three transitions. These are sampled
instruction-range weights within that function, not removable cycles.
`analysis/read-mode-samples.json` and `read-mode-attribution.json` preserve
the 1,292/1,324 samples and their exact range classification.

SAO executes 115 Generic blocks with **77,836 sequences**. The diagnostic
image records **233,508 extra fields / 233,163 transition fields**; zero-width
counts are **134,105 / 42**, wide counts **99,242 / 232,765**, and physical-tail
fallbacks **161 / 356**. Thus **332,007 of 332,524 nonzero fields (99.8445%)**
admit the bounded load. Original extra-field spans imply **45,833** padding
gathers of three or four bytes. Cold/prepared counts agree exactly. NCI and
X-ray controls execute no Generic fields in these six diagnostic calls.

The private kernel retains immutable Spec/mutable State object parameters,
local reader/remaining/LL/ML/OF cursors, all-return publication through defer,
and direct repcode mutation in State. Each nonzero field of at most 32 bits
uses `readSequenceFieldWide` only after proving logical bits and eight
physical bytes. All other reads use one shared cold helper with byte-span,
remaining-count and width values; it creates its own ordinary Reader and
advances the caller only on success. No hot Reader pointer crosses that
boundary, and no reservoir survives a sequence copy.

Mode and index checks, OF/ML/LL extras, checked lengths, rep mutation,
remaining decrement, LL/ML/OF transitions, terminal expectEnd, literal/match
copies and frame publication keep their original order. Private wide fields
retain ordinary fallback behavior. The optional diagnostic callback compiles
out of the measured probe; its extension stays in the experimental worktree.
No grouped sequence, parser proof, Raw array, copy kernel or routing policy
is introduced.

## Code and correctness evidence

The final native contracts and the 32-bit portable contracts each end 0,
**13/13 tests / 5/5 steps**. The 723-line test module compares full backing,
guards, Spec, State and Frame fields against the frozen ordinary oracle.
It covers admitted loads, physical seven/eight-byte headroom and bit
alignments, sums above 56 bits, private 33/64/65/255-bit extras, every
field/transition/error boundary and input overwritten by a preceding copy.
Actual wide-read counts are checked in native cases. The 32-bit route uses
the unchanged portable oracle.

The final uninstrumented probe and diagnostic builds each end 0 with
**11/11 steps**. All **144 original wire/lifecycle public calls** pass full
output, exact size, input snapshots and guards. The six final diagnostic
reports repeat those checks and preserve all original path counts. No full
candidate `test check check-wasm` or full144 performance confirmation follows
the performance rejection. Heap/RSS and stack high-water measurements are
outside this screen.

| Static function | Bytes | Instructions | Conditional branches | rbp/rsp references |
| --- | ---: | ---: | ---: | ---: |
| Prior object kernel | 3,896 | 929 | 91 | 213 |
| Final field kernel | 4,003 | 914 | 87 | 264 |

The stack count includes instructions with register operands as well as
memory operands. Full helper and wrapper assembly is also archived. Static
counts do not identify dynamic costs or prove a speedup.

Before timing, one shared-local-cache build installed the clean-main image
in the candidate directory. Machine-code checking detected the missing
native kernel; its 144 baseline receipts are in `history/shared-local-cache`
and supply no candidate evidence. Independent local cache rebuilding fixed
the artifact identity. An initial unmeasured field implementation grew to
5,143 bytes by repeating the cold gather; `history/inline-cold-reader` retains
its codegen and validation. The final shared-cold implementation was rebuilt
and revalidated before the only performance screen.

## Sampling and identities

The screen records **8 windows / 432 children / 7 qualified rows**. Mozilla
CPU11 exceeds the 1% SMT limit (1.38697%) and is retained; CPU2 qualifies.
Every window executes all six permutations of current/object/field once,
with three fresh children per role, two warmup and six measured internal
pairs. Selection minimizes combined native/reference measured time.
CPU choices are 11,2,13,4,6; no performance-selected retry occurs. Target CI
resamples 24 selected draw strata, seed0x20261214, 2,000 resamples, conditional
on the observed windows and child selections. No compiler is active at
screen start and no process is suspended. This is development-host evidence,
not a dedicated-host ratchet or a population/ASLR confidence interval.

The original Silesia 72 wires/144 calls, compressed sizes, L3/L19 settings,
batch policy 100/20/1 for64KiB/1MiB/full, caller-output lifecycles and one codec
thread match the frozen manifest. Cold uses `decodeFrameInto`/ZSTD_decompress;
prepared uses retained NativeFrameDecoder/ZSTD_decompressDCtx. Host is an
i7-10700K; compiler is Zig0.16.0 LLVM ReleaseFast, target
x86_64-linux-gnu skylake+pku+sgx. Reference is default-ASM libzstd1.6.0,
upstream01b7154f1172432f8abe9b3bb9909e14a1176b7d, library SHA256
`8e36d14e2cae38855a61a5ffdbd645d3bf24ec5c6e29ea7216ec3e112c676e2b`.

The candidate starts from `1c58a13708eee4194b570689ea1568eeb33492a9`.
The frozen current probe remains f49ded7f..., the object probe4cb54157...,
and the final field probe5508c498.... The separate clean-main probe99e9fc17...
has identical complete machine bytes to f49 for the four selected Huffman,
Generic wrapper and readMode functions. Seven clean-main source identities,
build command/exit and all five ELF images are retained. This proves the
declared four-function bridge, not full-program equivalence. The complete
eight-path production/build/tool gap from8e9f46b to1c58a13 is recorded.

## Offline replay

The 10,748,952-byte `raw.tar.xz` has SHA256
`26c225e35fc47425d2d13a21f55342318bc1b4ca9ba623fc36cb5ca0523e3c68`.
It retains925 indexed files /69,805,148 file bytes: all sampling and validation
receipts, source/patch/library/ELF/assembly, diagnostics and rejected history.
Original corpus payloads and build caches are omitted. Offline replay verifies
receipts and identities without rebuilding, profiling or decoding payloads.

```sh
sha256sum -c SHA256SUMS
taskset -c 0 python3 -I -B replay.py
```

The independent replay verifies every indexed member, all attempted windows,
role order and child selections, matched source/reference/fixture identity,
all144 public receipts, six diagnostics, fourteen complete function bodies,
ELF symbol/load ranges and the four-function current-source bridge. It
reconstructs all three contrasts and returns REJECT_TARGET_GAIN. Package-local
statistical/report helpers are pinned in `replay_support.py`.
