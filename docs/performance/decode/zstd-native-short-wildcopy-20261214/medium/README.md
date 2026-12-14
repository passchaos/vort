# Short forward copies limited to medium decode, December 14

This trial moves the 17--48 byte ordered fixed-copy kernel into a separate
helper. Only the existing medium Huffman executor calls it; the generic
`appendForwardWildcopy16` stays identical to main. The patch applies to
`7624c5d`, whose native source still matches the frozen `8e9f46b` baseline.

The three targets improve 1.25%, below the 3% adoption threshold. The three
controls reach 1.00023x. The `x-ray` control recovers from the global
variant's independently confirmed 0.97365x to 1.00588x, but the `nci`
target loses much of its measured gain. This trial is not adopted.
[Exact aggregate](aggregate.json) · [Global comparison](../global/README.md)

| Native lifecycle and frozen wire | Candidate / baseline | Selected CPU |
| --- | ---: | ---: |
| Cold `nci` 64 KiB L19 | 1.01734x | 1 |
| Prepared `nci` 64 KiB L19 | 1.01883x | 11 |
| Prepared `osdb` 64 KiB L19 | 1.00156x | 7 |
| Prepared `mozilla` 64 KiB L19 control | 0.99606x | 13 |
| Prepared `x-ray` 64 KiB L3 control | 1.00588x | 11 |
| Prepared `mozilla` full L3 control | 0.99878x | 2 |

The exact frozen wires/plaintext, caller buffers, cold/prepared lifecycle,
Zig 0.16.0 ReleaseFast, `skylake+pku+sgx`, i7-10700K single-thread policy
and pinned libzstd 1.6.0 match the global trial. Each row again uses eight
outer AB/BA pairs with three children per side, lowest combined-time child
selection, two warmup and six measured inner pairs. Point estimates use
selected medians; conditional paired-bootstrap estimates are stored
separately. All byte, guard, progress, lifecycle and identity checks pass.

Several initial rows fail the 1% SMT activity gate. Only missing cold `nci`
and prepared `osdb` rows are resumed after the initial six-row screen;
CPU 1 and CPU 7 respectively qualify. All failed windows remain archived.
The aggregate names every selected attempt, and every isolation record
confirms restoration of the locally owned Source build group.

ReleaseSafe passes 12/12 short-copy tests and 13/13 real medium/generic
capacity, error, progress and suffix tests. The ReleaseFast probe builds.
The helper preserves ordered overlapping loads/stores and the original
rounded write limit. No caller admission, repeat offset or error handling
changes accompany the helper selection.

## Code generation

The global and medium-only native medium symbols both contain 783
instructions, 189 static stack references, 13 calls and a `0x41a8` main
stack reservation. They occupy 3,401 and 3,403 bytes, respectively.
The global layout makes the short-copy block fall through and branches
to the long loop. The medium-only layout makes the long loop fall through
and branches to the short block. The vector registers, addresses and
ordered copy dependencies match. Two additional NOP bytes explain the
function size difference. Production caller instructions and stack
layouts are normalized-identical. [Recorded sizes](medium-codegen.json)

These observations do not establish the cause of the timing difference.
They justify a separate branch-layout experiment. No full matrix,
production adoption or performance leadership is claimed here.

## Replay

The archive includes every rejected and qualified child, merged and
initial selection records, build/test receipts, source/binary identities,
source patch, disassembly, helper scripts and process-state snapshots.
No historical libraries or corpus files are required for replay.

```sh
epoch=docs/performance/decode/zstd-native-short-wildcopy-20261214/medium
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 python3 "$epoch/replay.py" \
  "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
