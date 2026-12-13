# Zstd Source compressed-block read pilot

The candidate at `39f0ce6` adds an explicit block-read input contract
and reads the admitted compressed payload through the original callback.
History-backed output uses the idle staging workspace for that payload.
It can then run the existing resident block executor. A rejected trial
runs the paged executor over the same buffered bytes. A payload read
failure returns directly and leaves the block pending. By opting in,
the caller permits a payload read error to precede a format error.

The pilot also buffers staged output when the full wire payload and the
minimum reverse-reader page fit in the existing sequence page. This
branch uses the existing paged executor after the read. Both routes
retain the same caller workspace capacity and decoder size.

## Paired throughput

The baseline binary was built at `823123b`. The decoder, build and probe
inputs at `39f0ce6` are identical to that build. Measurements use a
single thread on an i7-10700K, Zig 0.16.0 ReleaseFast,
`x86_64-linux-gnu`, and `skylake+pku+sgx`. Both sides receive
the same frozen Silesia L3/L19 wires through callbacks and keep their
workspaces across runs. The pinned libzstd 1.6.0 uses warmed streaming
contexts and the same 64 KiB callback caps. AB and BA child processes
check exact output, exact decode progress, and guarded storage.

| Screen condition | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: |
| History full-file `sao` L19 | 1.73852x | 69.51% |
| History full-file `nci` L19 | 1.35438x | 81.53% |
| History full-file `x-ray` L3 | 1.06107x | 42.85% |
| History full-file `dickens` L3 | 1.60089x | 70.84% |
| Staged full-file `osdb` L19 | 0.92295x | 38.32% |
| Staged 1 MiB `ooffice` L19 | 0.99414x | 32.58% |
| Staged 64 KiB `dickens` L3 | 1.00276x | 31.05% |
| Staged 1 MiB `mozilla` L3 | 0.99260x | 38.05% |

On the complete 24-condition history-output matrix, throughput moves
from 513.36 to 786.17 MiB/s against 1,141.10 MiB/s for libzstd.
The paired throughput ratio is 1.53141x [1.52534, 1.53768]. The weakest
row is `x-ray` L3 at 1.07191x. The screen uses CPU 14 with
sibling 6, and the complete matrix uses CPU 2 with sibling 10.
The archive retains seven rejected windows from the complete matrix.

Across the 24 full files, Vort moves from 392,054 to 14,593 read calls.
Read bytes move from 119,048,661 to 119,029,669. Both probes make
9,886 sink calls and produce 423,877,160 bytes. In the staged screen
the `osdb` read count falls from 4,347 to 171 while throughput
falls 7.71%. These results motivate the follow-up history-only
candidate. Large Huffman literal sections in `x-ray` L3 also exceed
the literal page when staging holds the compressed payload.
[Source measurements](aggregate.json) · [Prior literal-size inventory](../zstd-source-fused-wrap-20261213/README.md#remaining-gap)

## Validation

ReleaseSafe passes 96/96 Zstd Source tests. The new witness covers
short reads with a high absolute offset, callback failure and early
EOF, sink backpressure, exact temporary capacity and one byte less,
format fallback from the buffered input, and guarded memory.
ReleaseFast passes three ByteSource tests. The first build caused
four resident-path failures because the optimized callback trampolines
shared an address. The corrected block wrapper enforces the declared
request cap before forwarding, and the focused test verifies that
each view provides its own capability. The archive retains both
source patches, the first failing log, and the build symbols.

## Replay

Run from the Vort checkout root. The archive keeps exact fixture
and executable identities, paired commands and measurements,
callback counts, contracts, and rejected windows.

```sh
vort_epoch=docs/performance/decode/zstd-source-block-read-pilot-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```
