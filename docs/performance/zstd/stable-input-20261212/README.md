# Zstd stable input versus copied input

The probe measures the native serial encoder at `8cfd972`, whose codec
source is the stable-input implementation from `588f561`. Both paths reach
the same incremental encoder with the same options and byte ranges. The
stable path binds the caller allocation and exposes successive prefixes.
The copied path offers the corresponding unread slices. Every measured
batch ends with a byte-for-byte comparison against the copied frame. The
probe decodes the reference wire and checks the complete plaintext.
[Input lifetime and correctness](../../../formats/zstd-stable-input.md)

| Selection | Lifecycle | Input | Copied MiB/s | Stable MiB/s | Speed ratio | Fixed-row 95% interval | Median peak reduction |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Fast compressed | Cold | 64 KiB | 76.72 | 80.15 | 1.0447x | 1.0431–1.0464 | 81.1 KiB |
| Fast compressed | Cold | 1 MiB | 54.08 | 55.70 | 1.0300x | 1.0275–1.0329 | 924.3 KiB |
| Fast compressed | Reused | 64 KiB | 80.71 | 80.98 | 1.0034x | 1.0012–1.0055 | 81.1 KiB |
| Fast compressed | Reused | 1 MiB | 55.37 | 56.34 | 1.0174x | 1.0150–1.0197 | 924.3 KiB |
| Raw/RLE | Cold | 64 KiB | 1,258.71 | 2,055.97 | 1.6334x | 1.6267–1.6403 | 81.1 KiB |
| Raw/RLE | Cold | 1 MiB | 3,957.24 | 5,396.05 | 1.3636x | 1.3574–1.3701 | 174.1 KiB |
| Raw/RLE | Reused | 64 KiB | 5,724.93 | 7,000.19 | 1.2228x | 1.2095–1.2364 | 81.1 KiB |
| Raw/RLE | Reused | 1 MiB | 5,455.33 | 6,849.53 | 1.2556x | 1.2481–1.2628 | 174.1 KiB |

Each group has 24 rows. Rates use the geometric mean of the input throughput
observations, and the speed ratio uses paired copied-time divided by
stable-time. The weakest point estimate is 0.9833x on `x-ray` with fast
compressed selection, reused state, and a 64 KiB input and input chunk.
Its interval is 0.9505–1.0049. The stable path retains zero block and history
byte capacity in every fresh resource observation. Peak reduction is the
median per-row difference in encoder-requested heap, measured with a fresh
encoder and a separate profile. That measurement applies to the fixture
regardless of the timing lifecycle. The caller's input and output buffers
are outside the codec heap profile.

## Measurement

The 192 rows use all 12 Silesia files at 64 KiB and 1 MiB, input chunks of
4 KiB and 64 KiB, and output slices up to 64 KiB. Both modes use checksums,
an exact size pledge with the content size emitted, a configured 512 KiB
window, and a maximum block size of 128 KiB. Cold batches construct and
destroy an encoder per iteration. Reused batches reset a retained encoder
per iteration, and each mode has its own encoder. Binding stable input is
timed. File reads, byte comparisons, and the memory profile run outside
timing.

Each row collects two warmup pairs followed by eight alternating timed
pairs of 32 iterations at 64 KiB or four at 1 MiB. The estimate weights rows
equally. The 95% interval resamples log ratios within fixed rows and
execution-order strata. It describes the observed timing variation for
this corpus and host.

The run uses logical CPU 15 of an i7-10700K development host, Zig 0.16.0
ReleaseFast for `x86_64-linux-gnu` with `skylake+pku+sgx`, one codec thread,
the `powersave` governor, and turbo enabled. The preceding native test
process continued on other cores during measurement. Its original affinity
was restored after the matrix completed. Every row's executable SHA-256
and affinity were checked against the capture manifest and CPU selection.
[Capture manifest](manifest.json) · [Affinity record](isolation.json)

## Reproduce and replay

```sh
zig build -j3 -Dtarget=x86_64-linux-gnu -Dcpu=skylake+pku+sgx \
  -Doptimize=ReleaseFast build-zstd-stable-input-bench
python3 tools/zstd/stable_input_matrix.py run \
  --corpus-dir "$silesia_files" \
  --probe zig-out/bin/vort-zstd-stable-input-bench --cpu 15 \
  --out-dir "$capture_dir"
```

The archive retains all raw pairs, output sizes, input and wire hashes,
and per-row probe provenance. To reproduce the stored summary offline,
from the repository root run the following commands.

```sh
archive=docs/performance/zstd/stable-input-20261212
replay_dir=$(mktemp -d)
(cd "$archive" && sha256sum -c SHA256SUMS)
cp "$archive/manifest.json" "$replay_dir/"
xz -dc "$archive/raw.jsonl.xz" > "$replay_dir/raw.jsonl"
python3 tools/zstd/stable_input_matrix.py replay --out-dir "$replay_dir"
xz -dc "$archive/summary.json.xz" | cmp - "$replay_dir/summary.json"
```

The follow-up profile and paired test of the rolling-history index are in
[Zstd fast incremental encoding without the unused history index](../fast-history-index-20261212/README.md).
