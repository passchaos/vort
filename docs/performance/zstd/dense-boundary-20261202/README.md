# Zstd dense boundary negative screen, 2026-12-02

Status: rejected performance candidate. Production decoder bodies are restored
to `2a4850f2`; the final source adds contract tests and a test-only compact
oracle. No experimental executor is linked into the ReleaseFast public probe.

The candidate separated Huffman preparation from the dense single-pass
FSE/literal/match executor. It borrowed the parsed section through private
pointer dispatchers and used a compact cursor with an `Error!void` hot ABI.
Preparation stayed before output publication; repcodes remained in-place;
reader/remaining/LL/ML/OF committed only on complete success. Wire/output and
LZ history overlap were not declared noalias.

## Whole-call decision

Both fixed 18-row comparisons completed six balanced external AB/BA pairs per
row: 36 rows, 216 external pairs and 432 verified child reports in total.
Each child retained two warmup and two measured Vort/reference pairs, pinned
libzstd 1.6.0, identical frozen wires, complete output/guards/input checks and
actual library mapping. Sampling used CPU15 on the i7-10700K, one thread,
Zig0.16.0 ReleaseFast and `skylake+pku+sgx`.

| Candidate compared with | Fixed two-row target GM | Paired 95% interval | All18 GM | Controls below0.98 |
| --- | ---: | --- | ---: | ---: |
| Original baseline | **1.00188179x** | **[0.99219555,1.01194677]** | 1.00198980x | **2** |
| Pure extraction | 1.02099646x | [1.01211605,1.02909198] | 1.01686321x | **1** |

The fixed target is Mozilla1MiB/L3 cold and prepared. Against original
baseline those rows are1.009834/0.993992x. XML64KiB/L3 cold/prepared are
0.978171/0.975345x, below the control floor. Against the extraction version,
Sao1MiB/L3 cold is0.973339x. All samples are retained; none was filtered or
retried. `verify.py` recomputes report values and independently bootstraps
external AB/BA strata within each fixed target row.

The predeclared gate requires target GM>=1.03 with confidence excluding parity,
known-weak-row repair>=1.20, controls>=0.98 and dedicated-host acceptance.
Both screens fail the target/control bar, and this was a development-host
screen. A positive comparison with the pure extraction version does not
establish improvement over the original baseline. Neither comparison is a
full product matrix or evidence of industry leadership.

The production route is restored. Keep the source/proof/negative samples as
searchable evidence; do not repeat this boundary shape as a presumed speedup.
The remaining throughput gap needs a larger measured decoder cost reduction.

## Functional validation retained

The screened candidate passed Native/x86/actual WASI14/14 contracts and all
72 frozen Zstd frames/288 full decode calls against plaintext and libzstd.
Its full ReleaseSafe codec regression passed **1492/1492 tests, exit0**.
After production rollback, all three14-test contract gates pass again.
The final restored source also passes **1492/1492 ReleaseSafe tests, exit0**;
its receipt is recorded in `terminal-receipt.json`.

The new dedicated tests cover496 frame pairs,28 prepared witnesses and24
wire/output backing comparisons, including short outputs, prefix/frame start,
Huffman/FSE tail corruption and truncation, repcode rotation, and EOF checking
before later history failure. Defined state and complete backing bytes are
compared; uninitialized entropy tails/padding are excluded.

An early prepared test compared a bare loop with a preflight wrapper. The
reference adapter now performs the same frame-start check; no error/progress
assertion was weakened. The rejected compact facade is guarded as test-only.
The final production diff contains no decoder-loop or Huffman-prepare change.

## Structural proof and its limit

Current post-retention whole-process physical profiles bind baseline ELF
`da12bc0e...`: dense self sample weight is25.79% cold/26.16% prepared. The
reference side remains in the denominator; profile wall times are excluded
from the paired source screen.

The first by-value tree-address attempt (`c1f7f381...`) replaced a1026B tree
copy with a1152B entire-section copy and was stopped before timing. The
corrected candidate (`688b4fb0...`) borrows caller section+0x78 through the
dense wrapper and borrowed Huffman helper; independent own-instruction/CFG
review finds no tree/section memcpy, memmove or manual copy in those functions.
The remaining <=7B helper copy gathers a short wire tail. The existing1152B
parse-result-to-owner copies were already in baseline and are excluded from
new savings; value-form fallbacks retain their own copies. No global zero-copy
or dynamic memcpy-count claim is made.

The hot executor has a216B local frame and no hidden bool-result pointer;
the outer wrapper still has16504B of literals/cursor storage. The borrowed
Huffman frame is4664B. These local frame facts do not prove total peak stack
or throughput reduction; the whole-call measurements reject adoption.

## Frozen identities and artifacts

```text
baseline    da12bc0ea87502188996d007720820c5e44189e3079780bb69caf43d04abab9c
extraction  a34bbed25d81e7b6e17dd487da63be9c33c1d8655f12eed8ecbf2cf6b4efcfe6
value-copy  c1f7f381674d3e9359533671e261141b29e9756c57221c619b8bd4680b82bd87
candidate   688b4fb0ab6178860a1c40e52cee74366316b077e2eb9ae04e2b43c6c2005d28
```

The candidate source epoch is2a4850f2 plus the frozen overlay, with
source/build/harness digest
`61b50ef90064d22167ed1b414fdb9f54bfe0f74e5f71a3be37e58674a342905e`.
`candidate-source.tar.gz` preserves all changed codec/build/test files and
patch. `proof.tar.gz` retains independent static findings for both attempts.
`capture.tar.gz` contains frozen ELFs, source bindings, failed/successful logs,
all432 raw reports, replay receipt, checkpoints and restored-route proof.
`profile.tar.gz` preserves the baseline perf data, self samples and annotations.
Annotation display percentages are not used as Vort-only phase timings.

```sh
zig build -j2 test-zstd-dense-boundary test-zstd-dense-boundary-x86 \
  test-zstd-dense-boundary-wasm -Doptimize=ReleaseSafe --summary all
zig build -j2 test-zstd -Doptimize=ReleaseSafe --summary all
python3 docs/performance/zstd/dense-boundary-20261202/verify.py CAPTURE \
  --screen-directory screen-baseline
python3 docs/performance/zstd/dense-boundary-20261202/verify.py CAPTURE \
  --screen-directory screen-extraction
sha256sum -c SHA256SUMS
```

Re-running the rejected source screen requires the frozen source overlay and
ELFs, not the final restored production route. `runner-origin.json` pins the
original sampling/reduction implementation and the topic/schema adaptations.
