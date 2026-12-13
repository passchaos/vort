# Zstd Source resident literal capacity and fixed-width copy

Two independent changes use the same measured resident wrapped-history
executor as their baseline. The capacity variant borrows the already
allocated block staging span when decoded literals exceed the literal
page. Wrapped output has a separate history reservation, and the
selected literal span is validated against the backing and other
workspaces. The copy variant reuses the fixed 16-byte literal move when
the current sequence covers the entire store and at least 16 initialized
literal bytes remain. The current match overwrites any bytes past its
literal run. All other sequences use the existing exact copies.
[Resident wrapped-history baseline](../zstd-source-fused-wrap-20261213/README.md)

## Throughput on frozen wires

Both Vort builds and libzstd use immutable memory-backed input in each
campaign. Vort retains the full backing and libzstd gets direct 64 KiB
windows. The same sink adapter limits individual writes to 64 KiB.
The 20 full-file Silesia L3/L19 conditions use the same workspace
geometry and compressed wires. The baseline and each variant run as
independent processes in AB and BA order. Each process alternates Vort
and libzstd for two warmup and six measured pairs. The table reports
geometric means over the 20 rows. Its libzstd rates come from the
variant process.

| Variant | Vort baseline MiB/s | Vort variant MiB/s | libzstd MiB/s | Variant / baseline (paired 95% interval) | Variant / libzstd |
| --- | ---: | ---: | ---: | ---: | ---: |
| Literal capacity | 590.69 | 603.14 | 1,134.92 | 1.02107x [1.01618, 1.02558] | 53.14% |
| Fixed-width copy | 599.96 | 585.28 | 1,154.25 | 0.97553x [0.97143, 0.97965] | 50.71% |

The capacity variant improves full-file `x-ray` L3 by **46.38%**
(1.45635–1.47077x), from **41.18% to 60.32%** of libzstd. Its Vort
read requests drop from **3,245 to 69** and physical bytes read from
**5,072,014 to 208**. The frozen wire has 53 of 66 blocks above
the literal-page limit, covering about 82% of its decoded bytes.
The two oversized `sao` L3 blocks account for 255,976 decoded bytes
and the row improves 3.87% (1.02288–1.05490x). The other eighteen
rows have zero blocks excluded by this literal-capacity condition.
[Per-row ratios, callback counts, and workspace bytes](aggregate.json)

An independent capacity repeat uses CPU 5 with sibling 13. It
repeats the target and both controls originally below 0.98x, with
four AB and four BA outer trials for each row. All three windows
qualify on the first attempt.

| Condition | Initial | Repeat | Paired 95% interval |
| --- | ---: | ---: | ---: |
| `x-ray` L3 | 1.46380x | 1.47589x | [1.47007, 1.48170] |
| `mr` L19 | 0.97179x | 1.01713x | [0.99821, 1.03643] |
| `xml` L3 | 0.96608x | 0.99833x | [0.99013, 1.00736] |

The `xml` L3 BA subset is 0.97361x, compared with 1.02367x
in AB order. The raw ledgers preserve this order sensitivity.
[Repeat estimates](aggregate.json)

The fixed-width variant improves `nci` L19 by **6.17%**
(1.02186–1.11282x), with identical callback counts. Fourteen of the
twenty rows fall below 0.98x, led by `samba` L19 at 0.94554x.
The entire variant misses the performance gate.
[Per-row paired estimates](aggregate.json)

The host is an i7-10700K. The single-thread Vort target is
`x86_64-linux-gnu`, Zig 0.16.0 ReleaseFast, `skylake+pku+sgx`.
The libzstd 1.6.0 pin is
`01b7154f1172432f8abe9b3bb9909e14a1176b7d` with GCC 11.4.0
and `-O3 -DNDEBUG -march=skylake`. The capacity campaign uses
CPU 15 and sibling 7, with six discarded isolation windows.
The fixed-width campaign uses CPU 2 and sibling 10, with zero
discarded windows. Qualification limits SMT sibling activity to
1%. Per-child RSS includes input and output verification buffers.
The manifests bind exact compressed sizes, wire hashes, workspace
sizes, commands, and executable digests.

## Per-side hardware counters

Separate diagnostic builds bracket each decoder's exact-output
batch with grouped opening-thread userspace counters on CPU 7.
Each entry is the median of six cycles/instructions/branch-miss
groups with no multiplexing, normalized by decoded bytes. The
counters include decoder and sink work. Output and guard verification
runs after counting. These observations are independent of the timing
matrix.

| Case | Implementation | Instructions per output byte | Cycles per output byte |
| --- | --- | ---: | ---: |
| `x-ray` L3 | Fused baseline | 34.59 | 14.24 |
| `x-ray` L3 | Literal capacity | 27.31 | 9.60 |
| `x-ray` L3 | libzstd in the capacity probe | 16.39 | 5.83 |
| `nci` L19 | Fused baseline | 5.22 | 2.75 |
| `nci` L19 | Fixed-width copy | 5.32 | 2.71 |
| `nci` L19 | libzstd in the fixed-width probe | 2.63 | 1.79 |

The `x-ray` capacity variant removes 21.05% of the baseline's
instructions per byte and still uses 1.67 times libzstd's.
On `nci`, fixed-width literals reduce median branch misses per
byte by about 14% while instructions increase by about 1.8%.
The remaining work includes sequence decoding and match execution;
these counters cover the complete decoder calls.
[Counter groups and raw build identities](aggregate.json)

## Validation

Native ReleaseSafe passes 14/14 focused tests for the capacity
build and 15/15 for the fixed-width build. The capacity test
provides a one-byte-short literal page and forbids source reads
over the literal streams. It verifies successful output and
unchanged contents of that page while the decoder borrows staging.
The copy test checks literal lengths, source offsets, and sequence
lengths with overlapping matches and sentinel bytes on both sides.

An additional capacity test cuts the output cap one byte short
after delivering a raw prefix. It observes tentative changes in
the uncommitted reservation before the fallback reports an early
callback error. The already acknowledged history and sink prefix
retain their exact bytes. The guard beyond the cap stays intact.
On retry the ordinary executor reports `OutputLimitExceeded`
with zero additional sink bytes.

The capacity source with that additional test passes 15/15
focused tests and 244/244 native, i386, and WASI Source tests
across 16/16 build steps. The existing callback differential
against the pinned libzstd passes 11/11 build steps. The late
trial test and frozen-wire benchmarks exercise the resident
route. The archive records the tested patch separately from the
two timing patches.

## Disposition

The capacity change remains on the experimental resident executor.
It repairs the measured large-literal cliff with the same workspace
allocation. Its matrix gain is 2.11%, below the default 3% bar,
and the underlying resident path still needs adoption evidence
on the production callback and linear-history routes. The
fixed-width literal change stays out of the combined experiment.
The next kernel comparison can isolate sequence transitions and
contiguous match copies on the now-admitted `x-ray` L3 and on
`nci` L19.

## Replay

The archive contains the exact patches and executable identities,
all selected and discarded timing windows, the repeat controls,
raw counter groups, and test logs. The first capacity attempt
also records the validator rejecting the resident reference's zero
callback reads. The admitted campaign checks those counts against
the residency option. Run the offline replay from a Vort checkout.

```sh
vort_epoch=docs/performance/decode/zstd-source-capacity-copy-20261213
(cd "$vort_epoch" && sha256sum -c SHA256SUMS)
vort_copy=$(mktemp -d)
tar -xJf "$vort_epoch/raw.tar.xz" -C "$vort_copy"
bash "$vort_copy/replay.sh"
cmp "$vort_copy/aggregate.json" "$vort_epoch/aggregate.json"
```

Apply either timing patch from the archive's `capacity` or `copy`
directory to a clean worktree at `f869f9a`. The previous fused
probe is pinned by its build record and patch under `baseline`.
It was built at `406b005`. The original live commands use the
recorded frozen inputs and libzstd build.
