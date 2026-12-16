# Zstd Generic admission from parsed width metadata

In the frozen corpus, a constant-time bound admits **157 of the 160**
blocks admitted by the existing Generic FSE scan. The other three
continue through the exact scan. Taking the constant-time path for
those 157 blocks avoids inspecting **43,552 expanded table entries**.
The projection admits all **115 SAO full L3** Generic bulk blocks and
avoids 31,488 entry visits on that wire.

| Frozen wire | Generic blocks | Exact scan admits | Metadata admits | Expanded entries avoided |
| --- | ---: | ---: | ---: | ---: |
| Mozilla full L19 | 16 | 4 | 4 | 1,184 |
| Mozilla full L3 | 38 | 22 | 20 | 5,536 |
| Ooffice full L3 | 3 | 3 | 3 | 864 |
| Samba full L3 | 1 | 1 | 1 | 256 |
| SAO 1 MiB L3 | 14 | 14 | 14 | 4,224 |
| SAO full L3 | 115 | 115 | 115 | 31,488 |
| XML full L19 | 1 | 1 | 0 | 0 |
| Total | 188 | 160 | 157 | 43,552 |

## Proof and fallback

The parsed-table certificate bounds each active table's field
contribution by its maximum extra width plus its accuracy log.
The sum bounds every complete nonterminal sequence. This reuses
the [constant-time Wide bound](../zstd-normalized-width-20261216/README.md)
without the Wide requirement that ML extra width be zero.

Only the existing fresh all-FSE, nonterminal, complete-word and
four-stream dispatch can take the shortcut. When metadata is
unknown or the conservative sum exceeds 56, run the original scan.
The exact scan accepts three conservative misses in this corpus.
It rejects six other fresh blocks. The remaining 22 Generic blocks
lack fresh all-FSE provenance and use the prior route.

| Frozen wire | Raw block-header offset | Exact bits | Metadata bound |
| --- | ---: | ---: | ---: |
| Mozilla full L3 | 3,840,023 | 56 | 57 |
| Mozilla full L3 | 18,021,793 | 55 | 58 |
| XML full L19 | 305,368 | 54 | 57 |

## Archived attribution

The verifier joins 72 frozen compressed wires to the prior actual
LargeFour observation records by SHA256. Each observed source pointer
offset identifies a unique compressed block. The verifier recovers
sequence mode provenance from the wire, including Repeat resolution,
and applies the existing Medium, Split and Generic admission geometry.
The resulting Generic block counts match the observed Generic counters
for every wire. The source-plus-metadata attribution predicts bulk
eligibility. For SAO full L3 the earlier dynamic GDB count also
confirms 115 bulk entries and zero checked Generic entries per
decode. [Offset and route observations](../zstd-current-path-coverage-20261215/README.md)
[Bulk entry observations](../zstd-generic-bulk-tail-20261216/README.md)

## Actual decoder entry counts

The candidate and its scan-based Generic control share the same
constant-time Wide snapshot. The candidate changes the Generic proof
to use metadata first and retains the exact scan on a conservative miss.
ReleaseSafe Generic and Wide contract suites each pass 13 tests, and
the ReleaseFast candidate passes all 144 public API conditions across
72 frozen wires. Under GDB, the exact-scan, Generic bulk and checked
entries match the frozen wire study on eight conditions.

| Frozen condition | Exact scans per decode, control → candidate | Bulk entries per decode | Checked entries per decode |
| --- | ---: | ---: | ---: |
| SAO full L3, cold and prepared | 115 → 0 | 115 | 0 |
| Mozilla full L3, cold and prepared | 27 → 7 | 22 | 17 |
| XML full L19, prepared | 1 → 1 | 1 | 3 |
| Dickens 1 MiB L3 prepared, NCI 64 KiB L19 cold and X-ray 64 KiB L3 prepared | 0 → 0 | 0 | 0 |

The eight conditions use both linked images with 16 GDB receipts.
The archive binds the breakpoint addresses to the ELF symbols and
checks the raw public probe reports, including original wire hashes.
These entry counts measure work removed. Matched throughput timing
is a separate pending comparison.

## Offline replay

Replay uses the existing current-path coverage archive and the
byte-verified restored fixtures from the
[composition experiment](../zstd-sao-composition-20261216/README.md).
Run these commands from this document's directory to replay the wire
classification.

```sh
sha256sum -c SHA256SUMS
coverage=$(realpath ../zstd-current-path-coverage-20261215/raw.tar.xz)
scratch=$(mktemp -d /tmp/vort-generic-metadata-replay.XXXXXXXX)
tar -C "$scratch" -xf raw.tar.xz
cd "$scratch"
sha256sum -c SHA256SUMS
taskset -c 0 python3 -B verify_generic.py native-frozen.json "$coverage" zstd.zig result.json --replay
```

The entry counts and public reports replay from the separate linked
archive with Python and binutils. Run this from the same directory.

```sh
sha256sum -c SHA256SUMS
scratch=$(mktemp -d /tmp/vort-generic-linked-replay.XXXXXXXX)
tar -C "$scratch" -xf linked.tar.xz
cmp result.json "$scratch/wire-census.json"
cmp linked-result.json "$scratch/linked/result.json"
(cd "$scratch" && sha256sum -c SHA256SUMS)
taskset -c 0 python3 -B "$scratch/verify_linked.py"
```
