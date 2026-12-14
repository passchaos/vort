# Oversized raw literals in buffered Zstd staging

Trial `cb21903` reuses the two entropy pages for raw literals
and reverse sequence bytes after the sequence header is
prepared. The fused sequence loop writes into the existing
staging block. The first trial added 29 read calls to the
undersized-workspace contract. The corrected trial bounds
the metadata size and checks possible capacity before
reading the literal prefix. The original read-count assertion,
short read retry, exact output and malformed reverse-stream
checks pass in the 133-test Debug Source suite. The
ReleaseFast probe build also passes.

## Paired pilot

Both probes use the same full Silesia L3/L19 wires,
warmed workspaces, 64 KiB input and output caps, and
independent staging on an i7-10700K. Compilation uses
Zig 0.16.0 ReleaseFast for `skylake+pku+sgx`, with
pinned libzstd 1.6.0. Each wire uses four AB and four BA
outer pairs. Five rows qualify on CPU 10 and two on CPU 13.

| Full-file wire | Baseline MiB/s | Trial MiB/s | Trial / baseline | Trial / libzstd |
| --- | ---: | ---: | ---: | ---: |
| `x-ray` L19 | 295.53 | 336.35 | 1.13810x | 57.03% |
| `sao` L19 | 400.36 | 457.74 | 1.14332x | 59.57% |
| `samba` L19 | 856.37 | 874.73 | 1.02145x | 57.05% |
| `mozilla` L19 | 506.11 | 504.98 | 0.99777x | 55.64% |
| `x-ray` L3 | 564.27 | 563.85 | 0.99927x | 73.11% |
| `sao` L3 | 498.43 | 499.91 | 1.00298x | 59.03% |
| `ooffice` L19 | 392.90 | 393.37 | 1.00119x | 55.29% |

The seven-row geometric mean rises from 477.58 to 497.48
MiB/s, or 1.04166x [1.03760, 1.04564]. Read and write
callback counts and byte totals match on all seven controls.
This pilot compares the trial directly to `a7e2e4b`.
[Exact estimates](aggregate.json)

## Full-file matrix

All 24 frozen Silesia wires qualify on CPU 15. The same
baseline moves from 666.51 to 676.65 MiB/s geometrically,
or 1.01521x [1.01043, 1.02011], reaching 60.44% of libzstd.
The lowest point is `ooffice` L19 at 0.98013x.
`sao` L19 reaches 1.20278x, `x-ray` L19 reaches
1.07522x, and `mozilla` L19 reaches 1.03953x.
The full-file geometric mean stays below the 3% adoption
threshold. The candidate remains experimental.
[Full-file estimates](full/aggregate.json)

## Cycle samples from the baseline

Five LBR profiles of `a7e2e4b` qualify on CPU 5 with
sibling 13. They measure userspace cycles across both
decoders, adapters and validation within the paired process.
The raw captures preserve call stacks and sampled instructions.
The memcpy callers are mapped back to source using the
measured ELF's addresses and debug information.

| Buffered staged wire | All process samples | Samples in memcpy called from historical ring copy | Share |
| --- | ---: | ---: | ---: |
| `x-ray` L3 | 8,694 | 388 | 4.46% |
| `x-ray` L19 | 14,409 | 1,220 | 8.47% |

The two dominant ring return addresses are
`0x1359719` and `0x135972e`, from the two parts of
`history_workspace.Binding.copyBack` inside the oversized
staged sequence loop. The profile records the sampled
code locations. It selects a follow-up trial on bounded
match copies within that loop. [Call site counts](copy-sites.json)

```sh
epoch=docs/performance/decode/zstd-source-staged-large-raw-20261214
(cd "$epoch" && sha256sum -c SHA256SUMS)
copy=$(mktemp -d)
tar -xJf "$epoch/raw.tar.xz" -C "$copy"
bash "$copy/replay.sh"
cmp "$copy/aggregate.json" "$epoch/aggregate.json"
cmp "$copy/copy-sites.json" "$epoch/copy-sites.json"
(cd "$epoch/full" && sha256sum -c SHA256SUMS)
full=$(mktemp -d)
tar -xJf "$epoch/full/raw.tar.xz" -C "$full"
bash "$full/replay.sh"
cmp "$full/aggregate.json" "$epoch/full/aggregate.json"
```
