# Zstd bounded copies in fused history match loops

The `7699110` trial uses a single 16-byte move for a match of
up to 16 bytes when the source is at least 16 bytes back in
the initialized prefix and the destination vector fits the
block and frame ceiling. It shares this rule between the
contiguous-literal and dual-page sequence loops. The checked
copy handles overlapping and short-reservation cases. The
existing wrap handler supplies prior-run matches.

The baseline is the `1160229` dual-page Huffman build.
Both probes use buffered history output with two extra
blocks, 64 KiB I/O and warmed decoders. CPU 12 of the
i7-10700K runs one thread. Both probes use Zig 0.16.0
ReleaseFast for `skylake+pku+sgx`. The pinned reference is
libzstd 1.6.0. The six complete Silesia wires each use four
AB and four BA outer pairs and verify full plaintext,
guards, progress and retained workspace sizes.

The geometric mean rises from 537.28 to 593.23 MiB/s
or 1.10415x [1.09897, 1.10936], reaching 77.37% of
libzstd in the matched group.

| Full-file wire | Candidate / baseline, paired 95% interval | Candidate / libzstd |
| --- | ---: | ---: |
| `x-ray` L3 | 1.07356x [1.06829, 1.07854] | 90.62% |
| `x-ray` L19 | 1.15224x [1.13507, 1.16864] | 83.25% |
| `sao` L3 | 1.08091x [1.07485, 1.08772] | 71.41% |
| `sao` L19 | 1.10582x [1.09043, 1.12190] | 78.39% |
| `ooffice` L3 | 1.08180x [1.06222, 1.09769] | 70.38% |
| `ooffice` L19 | 1.13284x [1.12158, 1.14403] | 72.14% |

The native Debug Source gate passes 137/137 tests and the
ReleaseFast probe build completes. The new boundary check
verifies a full vector inside the reservation, exact stores
at the ceiling and short-distance overlap. [Per-wire measurements](aggregate.json)

## Full-file matrices

CPU 4 qualifies all 24 buffered-history cases. An earlier
CPU 1 attempt yields zero qualified rows and remains in
the raw archive. The geometric mean rises from 810.45 to
886.31 MiB/s, or 1.09360x [1.08860, 1.09858]. All 24
rows improve. The lowest point is `nci` L19 at 1.03596x.
The candidate reaches 77.42% of pinned libzstd across the
matched matrix. Callback totals and retained workspaces
match between the Vort probes.

The both-resident matrix also qualifies on CPU 4. All 24
rows improve, with a minimum of 1.02905x on `xml` L3.
The geometric mean rises
from 805.83 to 879.04 MiB/s, or 1.09085x [1.08564, 1.09571],
reaching 76.71% of libzstd. Both sides use resident input
and Vort writes to history. [Full matrices](full/aggregate.json)

The `x-ray` L3 row improves from 646.51 to 699.16 MiB/s,
or 1.08144x [1.07962, 1.08334]. Its ratio to libzstd is
98.10% in the candidate process. The co-timed reference
ratio across candidate and baseline processes is 0.91426x.
The separate CPU 12 focused run reached 90.62% of its
co-timed reference.

## Independent x-ray L3 repeat

CPU 1 supplies an independent physical core for the same
two Vort probes and pinned reference. Four AB and four BA
pairs measure 644.15 to 694.10 MiB/s, or 1.07754x
[1.07393, 1.08148]. The candidate reaches 90.35% of libzstd.
The co-timed reference ratio is 0.99275x across candidate and
baseline processes. This repeat supports the earlier CPU 12
reference comparison. [Samples and reference drift](reference-repeat/aggregate.json)

The [144 cross-lifecycle controls](controls/README.md) leave
four ordinary staged rows below 0.98x after their first
independent retime. The second retime and ReleaseSafe
verification remain in progress.

```sh
epoch=docs/performance/decode/zstd-source-fused-bounded-match-20261214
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
(cd "$epoch/reference-repeat" && sha256sum -c SHA256SUMS)
repeat=$(mktemp -d)
tar -xJf "$epoch/reference-repeat/raw.tar.xz" -C "$repeat"
bash "$repeat/replay.sh"
cmp "$repeat/aggregate.json" "$epoch/reference-repeat/aggregate.json"
```
