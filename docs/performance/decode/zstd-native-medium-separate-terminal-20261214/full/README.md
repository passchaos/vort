# Full native Zstd out-of-line terminal comparison

The measured patch is the experiment at `8776cbb`.
The probe reuses the 72 caller-buffer fixtures from
[the production matrix](../../zstd-native-baseline-20261214/README.md).
Cold and prepared APIs both run in each condition, for
144 matched rows. Both probes use one i7-10700K thread,
Zig 0.16.0 ReleaseFast targeting `skylake+pku+sgx`, and the
same pinned libzstd 1.6.0.

Each row uses two alternating outer process pairs. Every
pair selects the least delayed of three children per probe
by the sum of both codecs' batch times. Each child uses
two warmups and six inner AB/BA pairs. Independent runs
use eight outer pairs on different physical cores. Only
windows with at most 1% measured SMT sibling activity are
eligible. The archive retains the over-limit windows.

| Lifecycle | Qualified rows | Candidate / baseline | Candidate / libzstd |
| --- | ---: | ---: | ---: |
| Cold | 72 | 1.00043x | 83.51% |
| Prepared | 72 | 1.00183x | 85.63% |

| Prepared control | Initial | Independent repeat | Repeat co-timed libzstd |
| --- | ---: | ---: | ---: |
| Full `mr` L19 | 0.95743x | 0.99907x | 0.99135x |
| `xml` 64 KiB L3 | 0.97595x | 0.98543x | 0.99925x |

The `nci` 64 KiB L19 row gains 5.40% cold and 6.06%
prepared. Both low controls clear the 0.98x floor on repeat.
The full matrices remain below the adoption bar, and the
candidate stays experimental. [Validated aggregate](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-native-medium-separate-terminal-20261214/full
(cd "$epoch" && sha256sum -c SHA256SUMS)
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/tools/decode" \
  python3 "$epoch/verify.py" "$epoch/raw.tar.xz" --check "$epoch/aggregate.json"
```
