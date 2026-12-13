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
The full buffered matrix, independent entrance controls
and whole-repository verification remain outstanding.
[Exact paired results](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-dual-page-main-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
