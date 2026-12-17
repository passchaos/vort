#!/usr/bin/env bash
set -euo pipefail
ipc_control=/tmp/boltha-ipc-match-front-linear-20261217/controls
ipc_cache=/tmp/boltha-ipc-match-front-linear-20261217/zig-cache
ipc_huff=/tmp/boltha-ipc-lz4-fast.a1yj4C/final/huffman_x2.o
for ipc_mode in before after; do
    ipc_module=/tmp/boltha-ipc-zstd-record-capacity-20261217/baseline-src/root.zig
    if [[ "$ipc_mode" == after ]]; then ipc_module=/home/passchaos/project-z/vort-ipc-match-front-linear-20261217/src/root.zig; fi
    taskset -c 0,8 zig build-exe --cache-dir "$ipc_cache" -lc \
        -O ReleaseFast -mcpu=native --dep vort -Mroot="$ipc_control/level.zig" \
        -O ReleaseFast -mcpu=native -Mvort="$ipc_module" \
        "$ipc_huff" -femit-bin="$ipc_control/$ipc_mode"
done
