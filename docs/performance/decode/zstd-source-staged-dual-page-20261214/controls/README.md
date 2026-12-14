# Staged dual-page cross-lifecycle controls

This comparison binds `a7e2e4b` and `e6b0291` to the same
frozen Silesia L3 and L19 bytes, workspaces and 64 KiB
callback limits. Both binaries use Zig 0.16.0 ReleaseFast
for `skylake+pku+sgx` on one i7-10700K thread. The co-timed
reference is pinned libzstd 1.6.0. Exact plaintext, guards,
progress and workspace capacity are checked in each row.

The 144 controls supplement the 24 buffered staged target
rows. Sixteen below-0.98x estimates receive an independent
retest on a different physical core with four AB and four BA
outer pairs. All 16 retimed point estimates clear 0.98x.

| Lifecycle | Cases | Initial candidate / baseline | Initial points below 0.98x | Repeat points below 0.98x |
| --- | ---: | ---: | ---: | ---: |
| Buffered staged full file | 24 | 1.05859x | 1 | 0 |
| Buffered history | 24 | 1.00190x | 2 | 0 |
| Resident history | 24 | 0.99771x | 2 | 0 |
| Ordinary history | 24 | 0.99186x | 5 | 0 |
| Ordinary staged full file | 24 | 1.00842x | 2 | 0 |
| Ordinary staged prefixes | 48 | 1.00356x | 4 | 0 |

The buffered staged `nci` L19 row moves from 0.94171x on
CPU 10 to 1.03160x [1.01035, 1.05183] on CPU 12. The co-timed
libzstd ratio moves from 0.97878x to 1.02411x. The lowest
independent point is buffered-history `xml` L19 at 0.98696x
[0.98325, 0.99057]. Other intervals cross 0.98x even when
their point estimates clear the control floor. All raw
qualified and rejected windows remain in the archive.
[Paired controls and retimes](aggregate.json)

The measured baseline includes bounded history matches.
A port onto the independent history-only candidate is
available for direct production-baseline comparison.
For `a7e2e4b`, ReleaseSafe Source portability passes all
17 steps and 264 native and i386 tests, with successful
WASI execution. The pinned Source/sink differential passes
all 11 steps. [Validation receipts](../validation/raw.tar.xz)

```sh
epoch=docs/performance/decode/zstd-source-staged-dual-page-20261214/controls
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
```
