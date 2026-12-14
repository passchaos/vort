# Isolated oversized staging cross-lifecycle controls

This campaign compares `121b095` to the history-only
probe built from `6f5fb21`. The freezes use the same full
Silesia L3/L19 bytes, warm workspaces, 64 KiB I/O and
pinned libzstd 1.6.0. Both Vort builds use one i7-10700K
thread and Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`.

Eighteen initial rows below 0.98x receive an independent
retime, including two buffered staged rows among the
24 target files and 16 rows among the 144 cross-lifecycle
controls. Seventeen retimed points reach 0.98x. The
buffered staged `mr` L3 point reaches 1.02064x
[0.99802, 1.04609]. The `nci` L19 point reaches
0.99569x [0.97902, 1.01353].

The remaining row is resident history `webster` L19.
The original point was 0.97277x with co-timed libzstd
at 0.99535x. The independent comparison is 0.95427x
[0.92792, 0.97990], with co-timed libzstd at 0.97811x.
This row keeps the candidate experimental pending a
staged code-placement comparison. [Exact controls](aggregate.json)

The wire has 322 Huffman blocks with at most 4,872
regenerated literals per block. It uses the ordinary
resident history kernel. Ten available selected history
symbols, including the sequence-executor callee, match
the baseline's normalized instructions and sizes. The
history sequence-executor address moves by 12,176 bytes,
shifting its 64-byte alignment by 16 bytes. The record
supports a code-placement experiment. [Disassembly comparison](disassembly.json)

ReleaseSafe Source portability passes 17 steps and all
262 native and i386 tests with successful WASI execution.
The fixed-libzstd Source/sink differential passes all 11
steps. [Validation receipts](../validation/raw.tar.xz)

```sh
epoch=docs/performance/decode/zstd-source-isolated-large-staging-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
