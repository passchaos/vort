#!/usr/bin/env bash
set -euo pipefail
ipc_prepared=/tmp/boltha-ipc-prepared-match-20261217
for ipc_mode in before after; do
    ipc_root="$ipc_prepared/baseline-src/root.zig"
    if [[ "$ipc_mode" == after ]]; then ipc_root=/home/passchaos/project-z/vort-ipc-prepared-match-20261217/src/root.zig; fi
    taskset -c 0,8 zig build-exe --cache-dir "$ipc_prepared/zig-cache" -lc \
        -O ReleaseFast -mcpu=native --dep vort -Mroot="$ipc_prepared/controls/level.zig" \
        -O ReleaseFast -mcpu=native -Mvort="$ipc_root" \
        "$ipc_prepared/kernel/huffman_x2.o" -femit-bin="$ipc_prepared/controls/$ipc_mode"
done
