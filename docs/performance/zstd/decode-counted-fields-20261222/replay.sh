#!/bin/sh
set -eu
package=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(git -C "$package" rev-parse --show-toplevel)
run=$(mktemp -d)
corpus=${1:?Specify the Silesia files directory}
ref=${2:?Specify the absolute path to the pinned libzstd}
printf 'Retaining samples in %s\n' "$run"
cd "$run"
tar -xJf "$package/measurements.tar.xz" shared main
cp shared/* main/measure.py main/guarded.py main/fixtures.py main/candidate.patch .
mkdir tree
git -C "$repo" archive e3146d052d12469dee4a54a6524ccc883a14225b src > source.tar
tar -xf source.tar -C tree
sh build-bridge.sh "$run/tree" "$run/base.so"
(cd tree && git apply "$run/candidate.patch")
sh build-bridge.sh "$run/tree" "$run/candidate.so"
cc -Wall -Wextra -Werror -O2 -std=c11 -Wl,-z,now probe.c -ldl -o probe
cc -Wall -Wextra -Werror -O2 -std=c11 -shared -fPIC trace.c -o trace.so
python3 -B fixtures.py fixtures "$corpus" "$ref"
python3 -B measure.py memory --memory --cpu 5 --pairs 1 --rounds 2 --batch-bytes 131072
python3 -B measure.py campaign --cpu 5 --pairs 8 --rounds 4 --batch-bytes 8388608
python3 -B guarded.py guarded
if [ "$#" -ge 3 ]; then
    python3 -B main/differential.py "$run" "$corpus" "$3" oracle.json
fi
