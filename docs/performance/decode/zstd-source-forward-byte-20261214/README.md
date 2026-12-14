# Zstd Source checked single-byte metadata reads

This trial proves the complete forward range against the stable
Source length and callback capacity at cursor initialization.
A valid range can request each required byte directly. All
requests, successful progress, EOF and short-read errors follow
the original ordering. An invalid range keeps checked access.
The test also verifies the largest representable source offset
and that a failed callback leaves cursor statistics unchanged.

The six ordinary staged full-file pairs use the frozen Silesia
wires and the released whole-page Source baseline. Both probes
use the same caller workspaces and 64 KiB I/O. Zig 0.16.0
ReleaseFast targets `skylake+pku+sgx`; one i7-10700K thread
runs against pinned libzstd 1.6.0.

The trial reaches **1.01836x** [1.01278, 1.02448] over Vort and
46.64% of libzstd. Co-timed libzstd reaches **1.01562x**.
Callback counts and byte totals are exactly unchanged. The
Debug Source suite passes 127/127 and the ReleaseFast probe
builds successfully. The observed gain is below the adoption
bar, so the implementation remains experimental.

[Exact measurements](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-forward-byte-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
