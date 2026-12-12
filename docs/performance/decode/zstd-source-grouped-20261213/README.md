# Zstd Source grouped fields and sequence execution

The baseline is the production decoder from `68bbd82`. The candidate
`81e1071` loads a group of sequence fields from an initialized reverse
page, then advances the same sequence state used by the paged reader. The
compressed-block executor advances literals and matches in one loop and
records the phase needed for retry. Dictionary-free matches entirely inside
the staged block go directly to the existing exact overlap copy kernel.

## Matched results

| Callback read and write cap | Rows | Baseline MiB/s | Candidate MiB/s | libzstd 1.6.0 MiB/s | Candidate / baseline | Paired 95% interval | Weakest row |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 72 | 169.66 | 233.52 | 1,237.44 | **1.37635x** | [1.37397, 1.37869] | 1.12171x |
| 4 KiB | 12 | 191.16 | 257.68 | 1,352.13 | **1.34799x** | [1.34427, 1.35172] | 1.17447x |

The 64 KiB median row gain is 1.37771x. The candidate reaches 18.87%
of libzstd on those rows and 19.06% on the 4 KiB subset. All eight
caller-buffer controls clear 0.98x. The weakest is prepared Zstd
`mozilla` 1 MiB L3 at 0.99154x with interval [0.98228, 0.99928].
The control probes have identical program headers, all 49 allocated
sections and all load segment bytes. [Recomputed statistics](aggregate.json)

The first candidate reached 1.37545x in the 64 KiB matrix and fell below
the control floor on full-file Brotli `samba` q11 at 0.97861x. Its A/A
interval was [0.96402, 1.01132]. All allocated sections matched and the
only two differing loadable bytes were the ELF section-header offset at
file offsets 40 and 41. The revision in this package confines the cached
load to the Source reader, with identical loadable bytes in the controls.
The recheck doubles independent process pairs for every control and retains
all 84 Source rows. Both complete trials are in the archive.

## Scope and validation

- Zig 0.16.0 ReleaseFast builds `x86_64-linux-gnu` for `skylake+pku+sgx`.
  Each timed child runs one thread on CPU 15 of the i7-10700K with powersave
  and turbo enabled. The recheck has 98 isolation observations, zero
  competing build or full-test sightings, and 0.6004% busy ticks on CPU 7.
- Both trials use the same 12 frozen Silesia files at 64 KiB, 1 MiB and
  full size, with Zstd L3 and L19. Each of the 84 Source rows retains
  AB and BA process pairs, two warmups and six measured pairs per child.
  Both Vort builds use the same decoder pages and staging capacity. All
  samples participate in the analysis. The first trial retains 216
  caller-buffer child reports and the recheck retains 432.
- Each measured batch validates plaintext, guards and exact input counts.
  Source callback counts and retained capacities agree between builds.
  The Source probe's ELF `.text` grows from 743,721 to 747,577 bytes.
- The Source reverse and history-workspace suites pass on native, x86
  and actual WASI. The reference replay also passes the upstream goldens,
  131,158 proper prefixes and both 128 MiB window cases. The resident
  group test checks each bit alignment and confirms zero read progress when
  the initialized page lacks the suffix.

The next measurement should locate the new balance between symbol table
selection, literal movement and match copying on the accepted loop.

## Replay

The archive keeps both trials' raw timing reports, fixture and executable
identities, code patches, build logs, ELF comparison and CPU observations.
Replay reconstructs the two Source matrices and both sets of caller-buffer
controls using the recorded `tools/decode` helpers.

```sh
vort_epoch=docs/performance/decode/zstd-source-grouped-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_replay_dir=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_replay_dir"
PYTHONDONTWRITEBYTECODE=1 python3 "$vort_epoch/replay.py" "$vort_replay_dir"
```

To repeat measurement, build `build-zstd-source-sink-compare build-decode-compare`
for both revisions with the target flags above. Place the binaries below
`base/bin` and `candidate/bin` in a fresh measurement directory. Use the
archived drivers and `measure.py --manifest` against the live frozen fixture
manifest. The initial candidate is also reproducible from its archived
patch against `3a6cd68`.
