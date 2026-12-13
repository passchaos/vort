# Zstd compact history controls

The same `cc7d89a` and `8adb268` executables used for the
[primary compact-history trials](../README.md) complete 168 controls.
Both decoders use warmed workspaces and a 64 KiB I/O cap. The host,
compiler, pinned libzstd 1.6.0 build and frozen compressed wires
match the primary experiment. Pairings hold the input and output
lifecycle fixed within each row.

| Paired control | Rows | Candidate / baseline, paired 95% interval | Initially below 0.98x | Below after retiming |
| --- | ---: | ---: | ---: | ---: |
| Ordinary input, staged full file | 24 | 0.99275x [0.98765, 0.99805] | 5 | 0 |
| Buffered input, staged full file | 24 | 1.01328x [1.00878, 1.01784] | 2 | 0 |
| Buffered input, history output | 24 | 0.99864x [0.99525, 1.00220] | 2 | 0 |
| Resident input, history output | 24 | 0.99572x [0.99017, 1.00121] | 7 | 0 |
| Ordinary input, history with two additional blocks | 24 | 1.00436x [1.00037, 1.00861] | 2 | 0 |
| Ordinary staged 64 KiB and 1 MiB prefixes | 48 | 0.99811x [0.99671, 0.99941] | 3 | 2 |

All 21 low control rows and both low primary rows receive four AB
and four BA outer pairs per row on independent physical cores.
Each harness verifies full output, guards, progress and callback
byte counts. The only controls still below 0.98x are both `webster`
64 KiB prefixes.

| Ordinary staged `webster` case | Initial ratio, CPU 14 | Independent ratio, CPU 7 | Independent reference ratio |
| --- | ---: | ---: | ---: |
| L3 | 0.96950x | 0.97032x [0.96457, 0.97571] | 0.98757x |
| L19 | 0.96569x | 0.97863x [0.97509, 0.98183] | 0.99736x |

The L3 independent interval lies below the control floor. The L19
interval crosses it. Their co-timed reference estimates remain in
the evidence. The compact-history code remains experimental.

The candidate adds 72 bytes to the decoder object. The three
instantiations of `driveWholePage` grow by 66, 28 and 29 bytes in
link order and their addresses move. The staged compressed executor
grows by 31 bytes. The cause of both `webster` regressions
remains unresolved. [ELF symbols](code-layout.json)

The raw evidence keeps zero-row attempts rejected by the global
competing-build check. The resumed resident campaign qualifies
12, 6 and 6 rows on CPUs 4, 2 and 5. The first control retime
excluded the rejected CPUs and found no eligible core. The
corrected retime excludes only CPUs that qualified original rows.
[Full estimates and independent repeats](aggregate.json)

```sh
epoch=docs/performance/decode/zstd-source-integrated-compact-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
