# In-place Zstd FSE confirmation

The independent repeat uses the same `0563bb0` and `1160229`
probes, two frozen Silesia L3 wires and lifecycle settings as the
[initial screen](../README.md). One i7-10700K thread runs with
64 KiB I/O caps and warmed decoders. Each wire receives four AB
and four BA outer pairs. Both probes verify the complete
plaintext, guards, progress and callback byte counts.

| Lifecycle and wire | Candidate / baseline, paired 95% interval | Co-timed reference |
| --- | ---: | ---: |
| Ordinary `sao`, CPU 12 | 0.98443x [0.97811, 0.99142] | 1.00766x |
| Ordinary `ooffice`, CPU 12 | 0.98371x [0.97421, 0.99314] | 0.98923x |
| Buffered `sao`, CPU 11 | 0.96543x [0.96086, 0.96959] | 0.99346x |
| Buffered `ooffice`, CPU 11 | 1.00003x [0.99278, 1.00720] | 1.00406x |

The ordinary group reaches 0.98407x [0.97806, 0.98980].
The buffered history group reaches 0.98258x [0.97835, 0.98696].
Buffered `ooffice` returns to parity while `sao` shows a
3.46% loss. Both group estimates repeat the initial slowdown.
The candidate remains experimental. [Complete repeats](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-prepare-fse-20261214/confirmation
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
