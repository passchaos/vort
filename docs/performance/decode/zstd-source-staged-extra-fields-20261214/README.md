# Grouped Source sequence extra bits

Trial `1320a47` uses one reservoir extraction for the
three extra fields in the resident Source sequence path
of `a7e2e4b`. It advances the local word once before
decoding the three FSE transitions. The original total
bit admission, individual field widths and checked tail
remain in use. The model checks 37,668 width triples
and cursor states. The runtime suite passes all 133 Debug
Source tests, and the ReleaseFast probe builds.

The exact full-file Silesia wires, warmed workspaces,
64 KiB input and output caps, and pinned libzstd 1.6.0
match both sides of each comparison. Both Vort binaries
use Zig 0.16.0 ReleaseFast for `skylake+pku+sgx` on
one i7-10700K thread. Each wire uses four AB and four BA
outer pairs. The archive keeps both timing lanes and
the source locations from the earlier qualified profiles.

| Source route | Rows | Baseline MiB/s | Trial MiB/s | Trial / baseline, paired 95% interval |
| --- | ---: | ---: | ---: | ---: |
| Buffered staged, CPU 14 | 5 | 572.60 | 555.25 | 0.96970x [0.96313, 0.97641] |
| Buffered history, CPU 15 | 3 | 646.23 | 619.75 | 0.95902x [0.95399, 0.96430] |

The staged `x-ray` L3 estimate is 0.95781x
[0.95211, 0.96422] with co-timed libzstd at 0.99976x.
Four staged conditions and all three history conditions
fall below 0.98x. The trial remains experimental.
[Exact paired results](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-extra-fields-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
