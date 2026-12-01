# Raw Deflate direct chunks final validation

The scratch-free borrowed-span entrypoints are saved in `be46ed2e`.
See [API and resource contracts](../../../formats/raw-deflate-direct-chunks.md).
They remove the compressed-input join allocation/copy requirement and preserve
the legacy join/snapshot APIs. No throughput ranking is claimed.

Final ReleaseSafe library gate:

```sh
taskset -c 0-7 zig build -j2 test check check-wasm -Doptimize=ReleaseSafe --summary all
```

Actual exit 0: **432/432 steps**, **6087 tests passed**, **2 skipped**.
All 2,257 frozen source inputs remain unchanged. Original command, terminal
receipt, logs and source manifests are retained.

Focused checks cover Native/x86/actual WASI direct decoding, wide decode
contracts, discontiguous spans, stored/fixed/dynamic blocks, dictionaries,
truncation, output bounds, borrow conflicts, exact prefix consumption and guard
bytes. The bounded Python-zlib differential passes 31 cases/148 executions;
72 frozen wires pass 144 Native/x86 children and 288 repeated direct calls.

Raw samples here are correctness observations. Compression/decompression
performance and matched competitor lifecycles require separate measurements.
