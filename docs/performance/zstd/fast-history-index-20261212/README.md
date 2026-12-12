# Zstd fast incremental encoding without the unused history index

The baseline is `c80b2ba`. Its serial incremental encoder hashes each
completed block into its rolling history index even when the fast block emitter
could never query that index. The legacy fast parser searches the current block.
The controlled fast parser receives retained history bytes and builds its own
match state. The candidate skips the rolling index for these paths and retains
the bytes supplied to controlled matching and external sequence producers.
The entropy routes that can query the index still request it.
[Block emitter](../../../../src/zstd/incremental/encoder/block_emitter.zig)

The local libzstd checkout at `01b7154f` puts the fast match table in the
matcher state and updates it during search. This experiment keeps Vort's
current parsing and only removes maintenance of the unused table.
[libzstd fast parser](https://github.com/facebook/zstd/blob/01b7154f1172432f8abe9b3bb9909e14a1176b7d/lib/compress/zstd_fast.c#L192)

## Cycle samples

The three 1 MiB profiles use the reused fast path with a 64 KiB input chunk.
They include both copied and borrowed input, plus the probe's setup and
validation. Exclusive cycle weights come from `cycles:u` at 199 Hz, with
no lost samples reported. The history symbol includes work besides hashing.

| Silesia input | Rolling history append | Fast sequence candidate |
| --- | ---: | ---: |
| `mozilla` | 15.57% | 33.06% |
| `nci` | 15.43% | 15.93% |
| `x-ray` | 9.89% | 35.19% |

## Results

Every one of the 120 conditions produces the same frame length and SHA-256
on both versions. Each primary group below has 24 conditions.

| 1 MiB fast path | Baseline MiB/s | Candidate MiB/s | Candidate/baseline | Fixed-row 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Copied input, cold | 54.88 | 61.69 | 1.12417x | 1.12023–1.12808 |
| Stable input, cold | 56.55 | 63.69 | 1.12619x | 1.12290–1.12931 |
| Copied input, reused | 55.94 | 62.41 | 1.11573x | 1.11136–1.12023 |
| Stable input, reused | 57.20 | 63.81 | 1.11557x | 1.11178–1.11939 |

The weakest primary result is 1.06336x for reused `dickens` with stable
input and 64 KiB chunks. The median reduction in requested peak heap is
1,572,992 bytes in each primary group. The single-block fast group means
range from 1.00157x to 1.00290x. Raw/RLE group means range from 0.99397x to
1.00812x. Eight controls fall below the 0.98x floor when counted by input
mode. The lowest is 0.94396x for cold Raw/RLE on the 1 MiB `x-ray` prefix
with copied input. [Full estimates](summary.json)

The targeted repeat covers all seven distinct conditions behind the eight
below-floor results. It uses eight measured batches per child, plus
interleaved same-binary A/A runs with the baseline executable. Every
previously below-floor ratio reaches 0.99158x–1.01280x on repeat. The
corresponding A/A ratios range from 0.98569x to 1.02119x. The original
matrix and the targeted repeat both inform the dedicated-host gate. Main
retains the original encoder, with the candidate patch held in this archive
for a full comparison on the dedicated host.
[Targeted repeat](confirm-summary.json)

## Measurement

The 48 primary conditions use 1 MiB prefixes of all 12 Silesia files, 4 KiB
and 64 KiB input chunks, and cold and reused lifecycles. There are 48
single-block fast controls at 64 KiB and 24 Raw/RLE controls spanning both
sizes and lifecycles with 64 KiB input chunks. Every condition times the
copied and borrowed input paths. Maximum block size is 128 KiB, the
configured window is 512 KiB, and the output chunk is 64 KiB. Frame size
and checksum are enabled.

Each condition uses AB and BA child-process pairs with one warmup and four
alternating copied/borrowed batches per child. The per-batch iteration
counts are 32 at 64 KiB and four at 1 MiB for fast encoding. Raw/RLE
uses eight times those counts. File reads and full wire comparisons
are outside the timing window. Each executable checks complete plaintext
and copied-versus-borrowed wire bytes. The runner requires the same wire SHA-256
and size in every child and verifies the input hash, frame geometry and
probe fingerprint. Each group weights its input conditions equally.
The interval resamples timing pairs within each fixed condition and ordering
stratum. Peak requested heap is from a separate fresh-encoder observation
and excludes caller input and output.

The development host uses an i7-10700K with logical CPU 15, Zig 0.16.0
ReleaseFast for `x86_64-linux-gnu` and `skylake+pku+sgx`, one codec thread,
the powersave governor and turbo enabled. Build and test jobs completed
before the paired run. The archive records the sibling-core counters.
The baseline executable matches the stable-input capture's SHA-256 and
the intervening revision changes only documentation.
[Stable-input baseline](../stable-input-20261212/README.md)

## Correctness

The new regression exercises fast encoding without either rolling-index
allocation, then switches the same context to the literal-only route and
checks that history indexing is available. Both frames decode to the
original bytes. The candidate passes 171 incremental and large-history
tests and compiles the four callback/stable-input WASI contracts.

## Replay

The archive retains the patch, build and contract logs, raw timing records,
CPU counters and cycle profiles. Replay uses the stable-input matrix helpers
from the measured source.

```sh
epoch="$PWD/docs/performance/zstd/fast-history-index-20261212"
replay_dir=$(mktemp -d)
(cd "$epoch" && sha256sum -c SHA256SUMS)
tar -xJf "$epoch/evidence.tar.xz" -C "$replay_dir"
git show c80b2ba:tools/zstd/stable_input_matrix.py > "$replay_dir/stable_input_matrix.py"
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$replay_dir" \
  python3 "$epoch/pair.py" "$replay_dir" | cmp - "$epoch/summary.json"
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$replay_dir" \
  python3 "$epoch/confirm.py" "$replay_dir" | cmp - "$epoch/confirm-summary.json"
```

Build both probes from `c80b2ba` with the command below, applying
`candidate.patch` before the candidate build. Copy the two executables into
a clean output directory as `base` and `candidate` alongside the patch.
Run the replay script with `--corpus "$silesia_files" --cpu 15` from the
candidate worktree to capture a fresh matrix.

```sh
zig build -j3 -Dtarget=x86_64-linux-gnu -Dcpu=skylake+pku+sgx \
  -Doptimize=ReleaseFast build-zstd-stable-input-bench
```
