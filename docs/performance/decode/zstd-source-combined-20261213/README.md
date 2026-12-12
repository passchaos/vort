# Zstd Source segmented history and cached reverse reads

This comparison pairs `815f410` and `68bbd82`. The candidate copies
the visible dictionary, retained ring, and current-output regions as
spans. The final span uses the existing overlap-aware match kernel. The
reverse reader decodes a little-endian machine word when the initialized
page contains that word. Narrow pages and page edges use the byte gather.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Weakest row |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 95.69 | 169.98 | 1,238.93 | **1.77629x** | [1.77348, 1.77890] | 1.36508x |
| 4 KiB | 12 | 107.58 | 190.53 | 1,345.96 | **1.77112x** | [1.76537, 1.77676] | 1.53211x |

Throughputs are equal-weight geometric means of the fixed rows. The
median paired 64 KiB gain is 1.70206x. The candidate reaches 13.72% of
libzstd on that matrix and 14.16% on the 4 KiB subset. The weakest
64 KiB row is `x-ray` 64 KiB L19. The eight caller-buffer controls
have a minimum point estimate of 0.99235x, with its interval
[0.98094, 0.99928]. The baseline and candidate caller-buffer executables
have the same SHA-256. [Machine-readable results](aggregate.json)

Every pair preserves callback byte and call counts and retained workspace
capacities. The Source probe's ELF `.text` goes from 745,977 to
743,721 bytes. Whole-child peak RSS ranges over the 64 KiB cohort reach
200,184 KiB for baseline and 200,320 KiB for candidate. Those maxima
include both decoders, fixture bytes, output buffers, and validation.

## Sampling and validation

- Zig 0.16.0 builds both sides in ReleaseFast for `x86_64-linux-gnu`
  with `skylake+pku+sgx`. All timed children run on logical CPU 15 of
  the i7-10700K, powersave, with turbo enabled. The measured window has
  98 isolation observations, zero competing build or full-test sightings,
  and 0.5804% busy ticks on SMT sibling CPU 7.
- The 72 Source rows cover the 12 frozen Silesia files at 64 KiB, 1 MiB,
  and full size, using Zstd L3 and L19. The 4 KiB lane selects 12 of
  those rows before timing. Each row retains an AB and a BA process pair
  with two warmups and six measured pairs per child. Libzstd resets its
  retained context and both sides use the same callback sizes. Each
  measured batch checks guards, exact consumption, and plaintext. All
  measured samples participate in the analysis.
- The caller-buffer controls retain interleaved A/B and A/A pairs for
  eight frozen rows. The raw archive includes 336 Source child reports and
  216 caller-buffer child reports, with the original order and warmups.
- The Source and caller-owned history suites pass on native, x86 and
  actual WASI. The ReleaseFast reference driver also passes the four
  valid and three invalid upstream goldens, all 131,158 proper prefixes
  and both 128 MiB window far-history cases. The incremental fuzz smoke
  executes 50 seeds. The exact-copy path continues to honor dictionary
  alias behavior and the logical bit cursor advances only after a successful
  read.

The next Source target is the sequence execution loop. The existing
caller page often already holds the sequence bitstream. The grouped FSE
field readers can consume that span after table admission, with the paged
reader available when the span crosses a page boundary.

## Replay

The archive retains the two build logs, executable hashes, applied
patch, fixture manifest, original paired reports and CPU observations.
From the repository root, extract the archive and run the replay with
the recorded `tools/decode` helpers. Replay validates the full sample
inventory and reconstructs both sets of paired statistics.

```sh
vort_epoch=docs/performance/decode/zstd-source-combined-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_measurement=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_measurement"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_measurement"
```

To sample again, build the two listed revisions with
`build-zstd-source-sink-compare build-decode-compare` and the recorded
target and CPU flags. Set each install prefix to the measurement
directory's `base` or `candidate`. Run the archived `measure.py` from
the repository root with `--manifest` pointing at the live frozen fixture
manifest and an output directory without earlier samples. The driver
validates every live wire, plaintext and reference-library hash before
collection.
