# Zstd Huffman word packing hardware diagnosis

A matched three-byte instruction control recovers part of the word-packing
regression. Clearing the upper vector state immediately before the legacy
SSE loop reduces counted decode cycles by **4.5–5.2% on SAO** and
**18.5–18.8% on X-ray**, with effectively unchanged retired instructions
and branches. The corrected experiment still needs **3.5–3.6% more SAO
cycles** and **16.0–16.4% more X-ray cycles** than the frozen Vort decoder
in a direct paired measurement. The diagnostic supports keeping this
candidate out of production.

| Prepared public decode | Original word / frozen cycles | VZEROUPPER / NOP cycles saved | Corrected word / frozen cycles |
| --- | ---: | ---: | ---: |
| SAO full L3 | 1.091–1.093x | 4.5–5.2% | 1.035–1.036x |
| X-ray 64 KiB L3 | 1.414–1.423x | 18.5–18.8% | 1.160–1.164x |

Each range spans two qualifying physical cores for that contrast.
Each reading is the median of four batches. Counters attach to the
opening thread, exclude kernel and hypervisor, and require enabled time
equal to running time. Batch counts cover Vort's public decode and loop
bookkeeping. Prepared priming, IO, clocks and full output validation sit
outside those counts. The compare program still runs the matched retained
libzstd API in each child. Reference calls have no direct batch counters
in these runs.

## Loop attribution

A lower-frequency epoch captures 54 single-event profiles in 27 paired
windows. Both prepared workloads qualify on two physical cores per event
under the 1% SMT cap. The raw kernel records contain zero lost and zero
throttled records. The initial fixed-period epoch has 38 windows and 76
children. Throttling affects 63 of 66 sampling captures, so the first
epoch is excluded from the matched attribution. The ten initial batch-counter
children use a separate event group and replay directly.

The table divides the raw event-period weights inside the word build's
X1 bulk loops by the weights inside the frozen build's X1 bulk loops.
The word side includes the original fallback loops. All addresses map
through recorded executable MMAP2 and ELF PT_LOAD records. Weights use
consecutive hardware reads. The retired store and L1-miss lanes check
the exact-IP flag. Periods from different event captures stay separate.

| Sampled event inside the Vort X1 bulk loops | SAO full L3 word / frozen | X-ray 64 KiB L3 word / frozen |
| --- | ---: | ---: |
| Retired stores | 0.502–0.505x | 0.321–0.332x |
| Cycles | 1.209–1.284x | 1.608–1.637x |
| Port 5 event | 3.196–3.352x | 4.911–4.912x |
| Execution stalls with an outstanding load | 2.770–4.399x | 13.357–17.091x |

The eligible L1-miss captures contribute at most four bulk-loop samples
per draw. Store-buffer stalls contribute zero X1 bulk-loop samples at
the chosen period. Sparse events limit inference. In particular, the
outstanding-load stall event can include L1 hits. Its weight does not
identify a memory level or a load instruction. The port 5 event is an
activity count, with sampling skid possible. It does not isolate a
particular shuffle, dependency or cause of saturation.

SAO's frozen five-symbol loop contributes 0.903–0.933 billion cycle
periods per draw. The sampled Dense, Wide, Generic and Generic reader
ranges together contribute 1.617–1.641 billion. The reference executes
its X1 ASM lane for SAO and its X2 ASM lane for X-ray. The ELF categories
cover different scopes, including a reference other bucket.
Only decode-batch counters exclude the compare harness and priming.

## Upper-vector-state control

The word owner uses 256-bit AVX instructions to byte-swap the private
lookup table. Its emitted legacy SSE loop follows that preparation.
The original owner emits VZEROUPPER only at return. An isolated worktree
build adds a three-byte NOP immediately before the legacy loop header.
A copy of that ELF replaces the NOP (`0f1f00`) with VZEROUPPER (`c5f877`)
at virtual address `0x124d478`. Across the two files, only those three bytes
differ. The loop backedge targets `0x124d47b`, so reset executes once per
owner call. The public API validation uses the patched diagnostic ELF.
It passes all **144 original wire/lifecycle cases**, including exact
output, output length, guards, and input preservation. The tested ELF is
an experimental control with diagnostic eligibility only.

The first two qualified windows per condition come from CPU order
11, 2, 13, 4, 6. The role order alternates within each event. SAO uses
eight decodes per batch and X-ray uses 640 for the counter runs.
The lower-frequency profiles double those batch sizes. Warmup pairs
are zero and the retained APIs prime before the batch loop. The
same-layout and corrected-versus-frozen comparisons preserve all
SMT-rejected windows. Their clocks carry PMU control overhead and
are excluded from throughput acceptance.

## Next decoder decision

An offline canonical walk counts `tree_width - 1` predictions at
actual pair starts 0 and 2 inside each original five-symbol batch.
It checks all four reader positions and bit extents at bulk exit.
The saved trees and unmodified wires give 911,525/1,779,336 hits on
SAO (51.23%) and 8,619/22,808 on X-ray (37.79%). Unsuccessful predictions
would add 19.51% and 24.88% to all original five-loop table accesses,
respectively, with current four-stream interleaving. This closes the
case for that fixed predictor without implementing a speculative branch.
The SAO sequence execution ranges warrant the next investigation.
For Huffman experiments on this x86 path, a new vector kernel should
verify the AVX/SSE handoff in machine code and separate shuffle cost
from lookup and refill cost.

## Identity and replay

The original word image is the rejected candidate from the
[guarded word packing screen](../zstd-huf-word-pack-20261216/README.md).
The f49 Vort comparator is the same frozen image used there. A clean
build of main `44102cec41574dccff378e870b678356156361b5` matches **all nine**
selected Huffman and sequence function bodies exactly. The archived
ELFs and function bytes verify this narrow bridge. Main's intervening
source changes from `def810e` affect controlled encoder matching only.
The reference is the pinned default-ASM libzstd 1.6.0 with the same
frozen SHA-256 as the word-packing screen. The probes use Zig 0.16.0
ReleaseFast, x86_64-linux-gnu, skylake+pku+sgx and one codec thread
on the i7-10700K. Original fixture dimensions, API choices and
SHA-256 are in the frozen manifest. No performance or memory
acceptance gate was run for the corrected control.

The archive preserves both PMU epochs, two decode-counter comparisons
of the reset control, public validation, exact executables, source
snapshots, commands, terminal exits, and the prediction census.
It contains 2,541 members and occupies 28,866,148 bytes compressed.
The uninstrumented compare programs perform full byte checks. The
offline archive verification validates their receipts and recomputes
all panels from the saved perf and child records. Zero-IP samples
stay outside the target ELF ranges. The census recomputation needs the
original wire files from the frozen manifest.

```sh
sha256sum -c SHA256SUMS
tmp=$(mktemp -d)
tar -xf raw.tar.xz -C "$tmp"
taskset -c 0 python3 -B "$tmp/producer/verify_bundle.py" "$tmp"
# With the original encoded corpus present
taskset -c 0 python3 -I -B "$tmp/producer/census.py" "$tmp/census"
```
