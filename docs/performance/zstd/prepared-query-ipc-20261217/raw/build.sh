#!/usr/bin/env bash
set -euo pipefail
ipc_prepared=/tmp/boltha-ipc-prepared-match-20261217
ipc_vort=/home/passchaos/project-z/vort-ipc-prepared-match-20261217/src/root.zig
if [[ "$1" == before ]]; then ipc_vort="$ipc_prepared/baseline-src/root.zig"; fi
taskset -c 0,8 zig build-exe --cache-dir "$ipc_prepared/zig-cache" -lc \
    -O ReleaseFast -mcpu=native --dep boltha -Mroot="$ipc_prepared/harness/boltha.zig" \
    -O ReleaseFast -mcpu=native --dep fbz --dep vort -Mboltha="$ipc_prepared/boltha-src/src/root.zig" \
    -O ReleaseFast -mcpu=native -Mfbz="$ipc_prepared/fbz-src/src/fbz.zig" \
    -O ReleaseFast -mcpu=native -Mvort="$ipc_vort" \
    "$ipc_prepared/kernel/huffman_x2.o" -femit-bin="$ipc_prepared/$1"
