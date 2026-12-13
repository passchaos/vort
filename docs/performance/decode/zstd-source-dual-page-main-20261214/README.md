# Zstd dual-page Huffman on the production baseline

The `6f5fb21` candidate brings dual-page Huffman to
the `c501b58` main baseline, whose latest codec source
commit is `663880a`. The compressed wire stays in
staging. Both entropy pages hold whole decoded literal
streams and the sequences write into the history reservation.
The dispatch targets buffered input with a reserved history
output block. The checked path handles errors and insufficient
page capacity.

Both probes are built from the recorded checkout sources
using Zig 0.16.0 ReleaseFast with `skylake+pku+sgx`.
The six full-file slow-wire cases use CPU 5 of an i7-10700K,
one thread, 64 KiB I/O and warmed decoder workspaces.
Both sides enable buffered input and history output with
two extra block slots. The reference is pinned libzstd
1.6.0 with `ZSTD_decompressStream`.

The six-wire mean rises from 471.55 to 529.20 MiB/s
or 1.12226x [1.11949, 1.12512]. The `x-ray` L3
wire rises from 328.68 to 640.77 MiB/s, reaching 82.92%
of libzstd. Both Vort probes verify the exact output,
guard bytes, progress and retained capacity on every row.

| Full-file wire | Candidate / baseline, paired 95% interval |
| --- | ---: |
| `x-ray` L3 | 1.94954x [1.94167, 1.95770] |
| `x-ray` L19 | 0.98988x [0.98274, 0.99641] |
| `sao` L3 | 1.04150x [1.03590, 1.04754] |
| `sao` L19 | 0.99807x [0.99126, 1.00410] |
| `ooffice` L3 | 0.99428x [0.98984, 0.99827] |
| `ooffice` L19 | 1.00167x [0.99406, 1.01037] |

Each row receives four AB and four BA outer pairs. The
candidate passes the 129-test native Debug Source gate
including retry, late failure, short reservation and
two-page capacity checks. Both ReleaseFast builds complete.
[Exact paired results](aggregate.json)

## Full-file matrix

The same probes complete 24 buffered-history Silesia
L3/L19 rows. The geometric mean rises from 781.96 to
808.30 MiB/s, or 1.03369x [1.02991, 1.03764].
The candidate reaches 71.31% of pinned libzstd.
For `x-ray` L3, a different core measures
328.68 to 641.30 MiB/s, or 1.95111x
[1.93552, 1.96612], and 83.12% of libzstd.
Retained memory and callback totals match between the
Vort probes throughout the 24-row matrix. [Full estimates](full/aggregate.json)

The first six rows qualify on CPU 6. The remaining 18
qualify on CPU 11 after rejected isolation windows.
The initial `dickens` L3 and `samba` L3 estimates are
0.97632x and 0.97947x. The co-timed reference estimates
are 0.97842x and 0.98670x. The independent retimes
clear 0.98x, along with the 11 initially low rows in the
[144 cross-lifecycle controls](controls/README.md).

## Release validation

ReleaseSafe Source portability passes 17/17 steps with
258/258 native and i386 tests and a successful WASI
runner. The fixed-libzstd Source/sink differential passes
11/11 steps. A source-identical rebase produces `be5118b`.
Its whole-repository `test check check-wasm` gate is
running. [Specialized validation receipts](validation/raw.tar.xz)

```sh
epoch=docs/performance/decode/zstd-source-dual-page-main-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
