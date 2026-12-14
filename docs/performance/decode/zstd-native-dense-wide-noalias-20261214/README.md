# Native dense/wide noalias: rejected seven-row screen

The four declared target rows improve `1.0038168129313239x` (+0.3817%)
over the frozen native baseline. The three control rows average
`1.002992613997167x` (+0.2993%). The target remains below the default
3% acceptance threshold, so this candidate is not adopted. This is a
seven-row screen; it supplies no full-matrix or industry-parity claim.

| Row | Role | Candidate / baseline |
| --- | --- | ---: |
| sao full L3 cold | target | 1.0037536574348105 |
| sao full L3 reused | target | 0.9974601218249936 |
| mozilla full L3 reused | target | 1.0067523356906574 |
| ooffice full L3 reused | target | 1.0073317746523887 |
| nci 64 KiB L19 cold | control | 0.9969693146125104 |
| x-ray 64 KiB L3 reused | control | 1.006488300789428 |
| xml 64 KiB L19 cold | control | 1.0055477118409215 |

[aggregate.json](aggregate.json) contains the independently replayed
selected median-time ratios, conditional paired bootstrap results and
original SMT qualification data. Those two estimators are retained
separately; the intervals are not a combined target acceptance interval.
All selected controls exceed 0.98x.

## Change and identity

Only the four production dense/wide call sites select explicit-spec native
wrappers with `noalias` on the spec and state pointers. Shared, portable
and diagnostic callers retain their ordinary entry points. The cores read
the optional explicit spec at the original point in their control flow.
The candidate does not include the independent medium noalias, grouped
generic reader or short-copy experiments.

The candidate checkout starts at
`d995a5287e0fbb75043e1fedd96a1f80a76c5bbe` and includes the exact
`source.patch` in [raw.tar.xz](raw.tar.xz), SHA256
`597d0117bcb7c4f829197cd997f7e7fee3789c8496ffb5267e125bf12e6cad89`.
The source fingerprint is
`f71f8f39f0842c014efad54b444b5bdd04e34f6b7a916e0681f7e16840b3ac07`;
the measured executable SHA256 is
`6c7e3c2a7f40193c248fc90a50e1a68be5fb3abe136027aeec48e1c08e52258d`.

The frozen baseline executable SHA256 is
`f49ded7f1bac72493c86eb47368d47cc3f9dd62c6436b62fa535dec92415989c`,
from revision `8e9f46beab8d882ebae7aa49990653bcabe65f70`.
Git comparison confirms that `src/`, `tools/`, `build.zig` and
`build.zig.zon` are identical between that revision and the candidate's
clean base. The frozen baseline records its revision rather than a full
source-file fingerprint.

Both probes use Zig 0.16.0 ReleaseFast, `x86_64-linux-gnu` and
`skylake+pku+sgx`, with one codec thread on an i7-10700K. Cold compares
`decodeFrameInto` with `ZSTD_decompress`; reused compares
`NativeFrameDecoder.decodeIntoSlice` with `ZSTD_decompressDCtx`.
Each task decodes the same frozen plaintext and compressed bytes. The
manifest includes their sizes, checksums and generation settings.

Pinned libzstd is 1.6.0, revision
`01b7154f1172432f8abe9b3bb9909e14a1176b7d`, built with GCC 11.4.0 and
`-O3 -DNDEBUG -march=skylake`; library SHA256 is
`ff67de9643e7cc0ce88265af3a6f4503c09ef107c094186980484751914ac9c8`.
The frozen environment records a development host, `intel_pstate`, the
`powersave` governor and enabled turbo. These are observational timings.
Allocation counts, codec peak memory and RSS are not measured by this
screen; any MaxRSS in build/test logs belongs to those processes.

## Sampling and preserved failures

Ten row windows retain 480 raw child reports. Each window has eight outer
AB/BA pairs, three children per side, two warmups and six internal measured
pairs per child. The child with the shortest combined Vort/reference batch
duration is selected. Full-file tasks use one decode per batch; 64 KiB
tasks use 100. Every child checks full output, guards and unchanged inputs.

The screen rejects three windows whose SMT sibling activity exceeds 1%:
two initial sao cold windows and one initial x-ray reused window. All ten
windows, their results, conditional intervals and isolation receipts remain
in the archive. Qualified rows use the saved physical CPU and sibling
data. During each window, the guard records pausing and resuming the
parent's active full-library gate. This does not establish the absence of
all unrelated host activity.

The first focused contract build fails because its tests access a private
`SequenceModeSpec.tables` method. The final patch exposes that helper only
through the test-support struct and updates the two test uses. Both the
failed and final receipts, plus the initial patch, remain archived.
The final ReleaseSafe contract gate passes 13/13 tests with exit zero;
the ReleaseFast public probe build passes 11/11 steps with exit zero;
`pilot.exit` is zero. This package contains no full-library success receipt.

## Static evidence and limits

[codegen.json](codegen.json) retains four baseline and four candidate
symbol statistics and the SHA256 of each archived disassembly. These are
static instruction, stack-reference and call counts, not executed counts
or measured stack memory. Changes in these counts did not produce a
useful end-to-end gain on the screen.

[route-census.json](route-census.json) records a static eligibility census
over 72 frozen Zstd wires: dense/wide covers 71 wires, 4,267 blocks and
28,083,862 sequences (91.56% of all sequences). This is routing coverage,
not a profile or fraction of decode time. The saved census has no
independent parser replay script in this package; its upstream wire paths
and revision are recorded, and it is not used in the performance decision.

## Standalone evidence replay

The archive contains the original manifests, exact validation modules and
producer scripts, all raw children, summaries, patches, disassemblies and
build/test receipts. It excludes probes, libraries, caches, plaintext and
compressed bytes. Replay verifies saved evidence without rerunning a
codec or needing historical checkout, corpus or library paths.

```sh
cd docs/performance/decode/zstd-native-dense-wide-noalias-20261214
taskset -c 0 sha256sum -c SHA256SUMS
taskset -c 0 python3 -I replay.py raw.tar.xz --check aggregate.json
```

Replay reconstructs the child choices, selected median ratios and every
conditional bootstrap (seed `0x20261214`, 2,000 resamples), verifies source
and probe identities, checks all expected child files and terminal focused
receipts, and compares its result with `aggregate.json`. It does not
independently reproduce the static route census or code-generation counts.
