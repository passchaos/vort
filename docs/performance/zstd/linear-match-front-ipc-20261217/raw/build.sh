#!/usr/bin/env bash
set -euo pipefail
ipc_screen=/tmp/boltha-ipc-match-front-linear-20261217
ipc_vort=/home/passchaos/project-z/vort-ipc-match-front-linear-20261217/src/root.zig
if [[ "$1" == before ]]; then ipc_vort="$ipc_screen/baseline-src/root.zig"; fi
taskset -c 0,8 zig build-exe --cache-dir "$ipc_screen/zig-cache" -lc \
    -O ReleaseFast -mcpu=native --dep boltha -Mroot="$ipc_screen/harness/boltha.zig" \
    -O ReleaseFast -mcpu=native --dep fbz --dep vort -Mboltha="$ipc_screen/boltha-source/src/root.zig" \
    -O ReleaseFast -mcpu=native -Mfbz=/home/passchaos/project-z/fbz/src/fbz.zig \
    -O ReleaseFast -mcpu=native -Mvort="$ipc_vort" \
    /tmp/boltha-ipc-lz4-fast.a1yj4C/final/huffman_x2.o -femit-bin="$ipc_screen/$1"
