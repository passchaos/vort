#!/bin/sh
set -eu
package=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(git -C "$package" rev-parse --show-toplevel)
corpus=${1:?Specify the absolute Silesia files directory}
ref=${2:?Specify the absolute path to the pinned libzstd library}
run=$(mktemp -d)
printf 'Retaining replay inputs and output in %s\n' "$run"
cd "$run"
tar -xJf "$package/observations.tar.xz" bridge.zig build-bridge.sh probe.c trace.c \
    measure.py confirm_adjacent.py fixtures.py holdout/fixtures.py confirm/small_fixtures.py \
    confirm/triplet.c confirm/physical_core.py confirm/resume_core.py stack/measure.c stack/collect.py contracts/bridge.zig \
    check_members.py error_contracts.py prepare_frozen.py candidate.patch members.json
mv members.json expected-members.json
git -C "$repo" archive a0bdcce1af718877d7d7d062218f7d2683dcfc3c src > source.tar
mkdir tree
tar -xf source.tar -C tree
sh build-bridge.sh "$run/tree" "$run/base.so"
(cd tree && git apply "$run/candidate.patch")
sh build-bridge.sh "$run/tree" "$run/candidate.so"
cc -O2 -std=c11 -Wall -Wextra -Werror -Wl,-z,now probe.c -ldl -o probe
cc -O2 -std=c11 -Wall -Wextra -Werror -shared -fPIC trace.c -o trace.so
cc -O2 -std=c11 -Wall -Wextra -Werror -Wl,-z,now confirm/triplet.c -ldl -o confirm/triplet
cc -O2 -std=c11 -Wall -Wextra -Werror -Wl,-z,now stack/measure.c -ldl -pthread -o stack/measure
python3 -B fixtures.py fixtures "$corpus" "$ref"
python3 -B holdout/fixtures.py holdout/fixtures "$corpus" "$ref"
python3 -B confirm/small_fixtures.py small/fixtures "$corpus" "$ref"
cp base.so candidate.so probe trace.so huffman.o bridge.zig build-bridge.sh probe.c trace.c \
    measure.py confirm_adjacent.py candidate.patch holdout/
taskset -c 0 python3 -B confirm/physical_core.py . paired 6
taskset -c 0 python3 -B confirm/resume_core.py . paired
for data in "$run" "$run/holdout"; do
    (
        cd "$data"
        python3 -B measure.py memory --memory --cpu 5 --pairs 1 --rounds 2 --batch-bytes 131072
        python3 -B measure.py campaign --cpu 5 --pairs 8 --rounds 4 --batch-bytes 8388608
        python3 -B confirm_adjacent.py guarded-confirmation
    )
done
cp base.so candidate.so probe trace.so huffman.o bridge.zig build-bridge.sh probe.c trace.c \
    measure.py candidate.patch small/
(cd small && python3 -B measure.py memory --memory --cpu 2 --pairs 1 --rounds 2 --batch-bytes 131072)
for data in "$run" "$run/holdout" "$run/small"; do
    python3 -B stack/collect.py "$data"
done
if [ "$#" -ge 3 ]; then
    frozen=$3
else
    frozen=$run/frozen
    python3 -B prepare_frozen.py "$corpus" "$ref" expected-members.json "$frozen"
fi
python3 -B check_members.py . "$corpus" "$frozen" members.json
cmp expected-members.json members.json

mkdir -p contracts/tree
tar -xf source.tar -C contracts/tree
(
    cd contracts
    zig build-obj tree/src/zstd_huffman_x2_object.zig -OReleaseSafe -mcpu=skylake+pku+sgx -fPIC -femit-bin=huffman.o
    for role in base candidate; do
        if [ "$role" = candidate ]; then
            (cd tree && git apply "$run/candidate.patch")
        fi
        zig build-lib huffman.o -dynamic -fPIC -lc -OReleaseSafe -mcpu=skylake+pku+sgx \
            --dep vort_zstd -Mroot=bridge.zig -OReleaseSafe -mcpu=skylake+pku+sgx \
            -Mvort_zstd=tree/src/zstd.zig --name vort_reserved_contract -femit-bin="$role.so"
    done
)
python3 -B error_contracts.py . contracts/results.json
