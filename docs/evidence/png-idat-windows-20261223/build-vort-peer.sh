#!/usr/bin/env bash
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: bash build-vort-peer.sh VORT_TREE [OUTPUT_ELF]" >&2
    exit 2
fi
root=$(cd -- "$(dirname -- "$0")" && pwd)
tree=$(realpath -- "$1")
output=$(realpath -m -- "${2:-$root/vort-peer}")
vail="$root/vail/archive_crypto/src/root.zig"
test -f "$tree/src/root.zig" && test -f "$vail"
zig version
if git -C "$tree" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$tree" rev-parse HEAD
    git -C "$tree" status --short -- src
    git -C "$tree" diff HEAD -- src | sha256sum
fi
flags=(-OReleaseFast -mcpu=native)
systemd-run --user --scope --quiet -p MemoryMax=25G -p MemorySwapMax=0 --collect -- \
    zig build-exe -fllvm -lc "${flags[@]}" --dep vort -Mroot="$root/vort-peer.zig" \
    "${flags[@]}" --dep vail_archive_crypto -Mvort="$tree/src/root.zig" \
    "${flags[@]}" -Mvail_archive_crypto="$vail" --cache-dir "$root/zig-cache" -femit-bin="$output"
sha256sum "$output" "$root/vort-peer.zig" "$root/build-vort-peer.sh"
