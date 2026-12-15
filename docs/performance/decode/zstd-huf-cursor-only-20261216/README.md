# Isolated absolute Huffman bit cursors

The isolated cursor candidate reaches **1.017591x** on SAO full L3 cold
and **1.027978x** prepared. The two-row GM is **1.022771x**, conditional
95% interval **[1.018023, 1.027545]**. All five aggregate controls meet
0.98x. Both SAO rows fall below 1.20x and target GM falls below 1.03x.
The candidate stays experimental.

| Frozen condition | Cursor / baseline | Baseline / libzstd | Cursor / libzstd |
| --- | ---: | ---: | ---: |
| SAO full L3 cold | 1.017591 | 0.654617 | 0.672476 |
| SAO full L3 prepared | 1.027978 | 0.653647 | 0.672300 |
| Dickens 1 MiB L3 prepared | 0.995878 | 0.854230 | 0.854610 |
| Mozilla full L3 prepared | 0.994374 | 0.793665 | 0.791638 |
| NCI 64 KiB L19 cold | 0.995794 | 0.775406 | 0.772201 |
| X-ray 64 KiB L3 prepared | 1.056954 | 0.894334 | 0.928537 |
| XML 64 KiB L19 cold | 0.996255 | 0.794235 | 0.785504 |

## Candidate boundary

Both roles use the outlined Medium source base `5222512`, the same base
as the [native-width table trial](../zstd-x1-native-width-20261216/README.md).
The Medium full-library gate was running when the screen completed.
The two staged batch modules match the frozen source hashes in the
earlier [absolute cursor campaign](../zstd-huf-bit-cursors-20261216/README.md).
The new patch applies the cursor only in Dense, Wide and Generic
whole-buffer private staging on x86-64. Both Medium routes, Compact,
Source and direct-output calls use the stock owner.

The staged owner keeps the X2 route and uses Complete11 for the X1 table.
The cursor starts after the existing destination and stream-initialization
checks. It admits width 9 or 10, at least 241 bits in each input lane, and
at least 12 or 11 literals in the fourth output lane, respectively.
The existing checked suffix finishes all four streams. Candidate files
are confined to the Huffman owner, routing and the two cursor modules.
The old 1.177800x/1.184767x SAO comparison includes the Generic bulk
and shared wildcopy overlays. The new source comparison isolates the
cursor without either overlay.

The stock reservoir's 2,919 linked bytes match exactly at the two
addresses `0x12b2680` and `0x12b2780`. The stock entry keeps its
two-argument source signature. Its address and body hash differ
between the images. The staged owner is 2,873 bytes and the width 9
and 10 entries are 2,042 and 1,885 bytes. The archive records the
addresses, sizes and body hashes of both images' selected symbols.
Throughput reflects each complete linked image.

## Correctness and execution

The two ReleaseSafe filters pass 14/14 cursor contracts and 13/13
split path differential tests. The cursor tests cover both windows,
sentinel and cursor arithmetic, lane boundaries, full valid bytes,
truncations, corruptions and guards. The ReleaseFast probe builds in
11/11 steps and passes all 144 frozen public conditions for decoded
bytes, counts, output guards and input preservation.

| Condition | Width-9 cursor calls per decode | Width-10 cursor calls per decode |
| --- | ---: | ---: |
| SAO full L3 cold | 228 | 76 |
| SAO full L3 prepared | 228 | 76 |
| Dickens 1 MiB L3 prepared | 0 | 0 |
| NCI 64 KiB L19 cold | 0 | 0 |
| X-ray 64 KiB L3 prepared | 0 | 1 |
| XML 64 KiB L19 cold | 1 | 0 |

GDB breaks at the two cursor entries in the exact ReleaseFast probe.
Each command performs two Vort decodes. Prepared adds one priming
decode. Debugger runs are separate from throughput samples.

## Matched timing and replay

The screen uses Zig 0.16.0 ReleaseFast, x86_64-linux-gnu
skylake+pku+sgx, i7-10700K, one codec thread and the pinned
default-ASM libzstd 1.6.0. Roles decode the same frozen Silesia wires.
Each attempted window alternates three child processes per role.
Children record two warmups and six measured native/reference pairs.
Least combined native/reference time selects each role's child.
The first window at or below 1% SMT sibling activity qualifies.
The second pass reverses condition and role order and uses a distinct
physical core. Intervals condition on qualified windows and selected
children. This is a caller-buffer throughput screen.

All **21 windows and 126 child captures** are preserved, including
seven rejected SMT windows. All 14 qualified windows replay. The
isolation record confirms that the three owned build processes were
inactive during timing and resumed with their original start times.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /dev/shm/vort-cursor-only-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/cursor_only.py" replay
```
