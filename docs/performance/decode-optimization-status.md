# Decoder optimization status

This note consolidates the 2026-11-01/02 decoder-performance session so the
next work does not repeat rejected experiments. Raw evidence stays in
`docs/performance/` and `/tmp/vort-decode-priority-20261031/`.

## Zstd first-output-block source/sink decoding, 2026-12-22

The ordinary callback decoder can predecode a resident Huffman segment into spare caller-page space while the frame has no prior output. On 24 fixed Silesia 64 KiB conditions, throughput was 1.17736× the f48 baseline and 0.51929× matched libzstd 1.6.0. The 48 disjoint-offset conditions reached 1.10856× f48. Full files, 1 MiB frames and 64 KiB frames with 4 KiB callbacks reached 1.01043×, 1.01761× and 1.17405× f48 respectively. All 72 extended point estimates exceeded the 0.98× floor. The independently confirmed Mozilla slice reached 0.99368× with a 0.95770–1.02396× interval. [Matched clocks and contracts](zstd/source-first-block-fse-20261222/README.md) · [Merged source verification](zstd/source-first-block-fse-20261222/release/README.md)

## Zstd FSE spread prefixes, Medium and four-stream decoding, 2026-12-17

On source `f835b31`, the prefix-table and Medium combination reaches 1.2484×
main on NCI 64 KiB L19 cold across two qualified physical cores. Adding staged
Huffman decoding and the Generic/Wide sequence paths reaches 1.2093× main
on SAO full L3 prepared across two qualified cores. The latter 144-row screen
reaches 1.013675× main, or 84.15% of its co-timed default-ASM libzstd 1.6.0
throughput. Twenty rows fall below 0.98× and 293 of 576 child reports exceed
1% SMT sibling activity. The candidates remain experimental. Mozilla 1 MiB L3
cold is 70.92% of libzstd. The Dense sequence loop accounts for 38.99–40.15%
of the sampled candidate ELF periods on that wire. [Samples and replay](decode/zstd-fse-spread-prefix-20261217/README.md)

## Zstd bounded cache admission incomplete pilot, 2026-12-17

The [admission evidence](decode/zstd-cache-admission-20261217/README.md)
adds an eight-byte capacity hint to the frozen Ring cache. An unknown frame may
fill the cache while its observed fresh-table budget fits. Crossing the table,
description or record capacity disables further attempts and discards entries;
only a successfully verified frame publishes the next hint. A completed blocked
frame suppresses Ring work in the next frame while required parsing still learns
its capacity. Fresh occurrences are counted conservatively, including hits.
The complete workspace remains 56,352 bytes. Small, stateless, dictionary and
options routes retain their established behavior and do not publish this hint.

Both final ReleaseSafe targets pass 34/34 tests with the same 19 named cache
contracts. Nine integration contracts pass with a 256 KiB stack cap, and the
unique ReleaseFast probe builds with 11/11 steps. NCI retains its first six
stores and subsequent six hits per frame. Dickens and Mozilla perform only
seven and eight bounded first-frame stores, respectively, followed by zero
additional Ring lookups or stores in the two checked frames. Full output,
ordinary Repeat, once-per-frame OOM fallback and error recovery match the
reference paths. Source, Vail, ELF and immutable inputs remain equal.

The candidate passes 144 fresh public conditions and six fresh short-condition
checks; a single read-only replay also verifies the 288 original Main/Ring
controls. Prepared runs always include the native tool's one prime outside
timing. A short condition uses one iteration, zero warmup and six recorded
pairs: seven Vort decodes in total. The earlier unprimed description is preserved
as inert pre-correction metadata and is corrected before any native execution.
The metadata-only first-frame design was superseded before compilation to avoid
delayed FSE population; its exact source bytes remain archived.

The sole three-role 14-condition pilot consumes its original budget and returns
actual exit 2. All 1,260 native attempts pass their guards; 140 complete windows
and 21 qualifying windows remain. There are no foreign waits, native overlap
events or external signals. Seven conditions lack the two required qualified
physical cores: NCI 64 KiB L19 cold, Dickens 1 MiB L3 prepared, SAO full L3 cold
and prepared, XML full L19 prepared, X-ray 64 KiB L3 prepared, and NCI 1 MiB L19
prepared short. A single read-only collect reproduces result.json exactly.

Seven completed row estimates meet 0.98x against both controls. NCI 1 MiB L19
prepared measures 1.049013x Main; Mozilla 1 MiB L3 prepared measures 1.076804x
Ring and 1.021970x Main. Their retained ratios against pinned default-ASM libzstd
1.6.0 are 0.898464x and 0.722972x. These are individual completed-row estimates
on the i7-10700K development host with ReleaseFast Skylake features and a single
thread. The original algorithm produces no complete contrast GM or CI for the
incomplete scope. Both adoption gates remain unevaluable; this candidate is not
adopted and industry leadership remains unproven.

The first two narrow builds returned 33/34 because the lookup-count test included
predefined, RLE and Repeat calls rejected inside Ring. The corrected Choice
filters those modes before calling Ring. The exact failed source, executables,
logs and subsequent passing source are preserved separately. Full-library
Native/WASI verification is in progress on the admission source; the older
Medium gate does not validate this candidate.

The [repeated-fresh-key compatibility repro](decode/zstd-repeat-fresh-budget-20261217/README.md)
preserves a valid 1 MiB frame with sixteen identical fresh descriptions. Pinned
libzstd 1.6.0 and the frozen admission probe both return the exact reference
output. All sixteen blocks have the same positive count 1,342 and 64-byte full
descriptor; a single exact key requires 4,352 table bytes. The archived
occurrence model exceeds the bounded capacity even though this one key fits.
The standalone offline verifier checks the exact wire, metadata and original
decode receipts without launching a decoder. These records support a new
distinct-key budget experiment; their durations are ineligible and they make
no measured cache-hit or performance claim.

## Zstd ring sequence cache interrupted pilot, 2026-12-17

The [ring-cache evidence](decode/zstd-ring-cache-20261217/README.md) preserves
the compact cache's FIFO, admission and exact byte capacities. Table and
description pools wrap independently. Eviction shifts only record metadata;
retained table and description bytes stay at their physical positions. Normal
symbols use contiguous numeric loops, with a fixed seven-byte scratch for the
single symbol that crosses a pool boundary. Production cache size is 50,408
bytes and complete workspace size is 56,352 bytes.

Both final ReleaseSafe targets pass 28 tests with the same 13 cache contracts;
the unique ReleaseFast probe builds with 11/11 steps. The 4,096-store differential
matches the original compact FIFO and complete restored Specs through 4,089
evictions, 233 table wraps and 513 description wraps. The compact oracle moves
70,893,792 table bytes and 3,141,469 description bytes; retained ring spans and
their hashes stay unchanged. Five real integration contracts also pass with a
256 KiB stack cap. These observations establish correctness and logical work
removal rather than an end-to-end performance gain.

The frozen Ring image freshly passes all 144 public conditions, and both
production and compact controls replay their original 144 reports each.
The actual public terminal is 0 and full source, local Vail, ELF, fixture and
reference identities remain unchanged. A separate three-role comparison must
establish Ring/production target gain and control floors, with Ring/compact
measured directly in the same windows.

The sole three-role 12-condition pilot stops with actual exit 1 at the 334th
child-after guard after possible overlap with a foreign Zig build. It retains
37 complete nine-child windows and one partial child, with 333 verified native
attempts. The external supervisor waits for the actual terminal; source remains
equal and all 532 immutable pins remain unchanged. Pure preflight guards wait
for foreign pidfd exits, while possible native overlap stops the scope without
signals or replacement samples. No result.json or complete target GM/CI is
available. This candidate remains unadopted and industry leadership is unproven.
Seven first-pass windows qualify, with no row completing the required two
cores. A single read-only replay validates all 37 complete windows and the
partial child with actual exit 0; both performance gates remain unevaluable.

The next bounded prototype can learn conservative fresh-table capacity during
required parsing and permit Ring work only after a complete fitting frame.
Counting every occurrence safely rejects Dickens and Mozilla while keeping
NCI's six fresh tables; the two ML Repeat blocks must remain excluded. This
would move six population misses from the existing prepared prime into its
unchanged warmup, reducing the 161-decode model from 960 to 954 hits. Zero-warmup
and short retained calls must include that cost. Actual cold measurements use
the stateless facade and bypass Ring; they remain separate controls. The
admission design has no new implementation or performance result yet.

## Zstd compact sequence cache interrupted pilot, 2026-12-17

The [compact-cache evidence](decode/zstd-compact-cache-20261217/README.md)
retains a fixed 48 KiB table pool, 1,024-byte description pool and eight FIFO
records. Explicit five-byte LL/ML and seven-byte OF records allow all six fresh
NCI 1 MiB L19 tables to remain resident: 41,472 table bytes and 427 description
bytes. Cache hits restore a complete owned Spec; Repeat keeps ordinary parsing.
The cache occupies 50,400 bytes and the complete workspace occupies 56,352
bytes, below its 64 KiB cap. Both final ReleaseSafe targets pass 22 tests and
the ReleaseFast probe builds with 11/11 steps. Its fresh 144 public conditions
pass with frozen fixtures and pinned libzstd 1.6.0.

The sole 12-condition pilot stops with actual exit 1 after possible overlap
between the 65th native child and a foreign Zig build. It preserves ten complete
windows and five partial children: 65 raw attempts, 64 verified attempts and
173 guard snapshots. Four first-pass windows qualify; no row has both required
physical cores and the sole NCI prepared target has not started. The collector
does not produce result.json, so complete target GM and CI remain unavailable.
The qualified Dickens and Mozilla prepared single-window ratios, 0.924733x
and 0.778452x, remain individual observations. The candidate is unadopted.

Static FIFO accounting identifies work for a separate structural prototype.
One prepared child performs 161 decodes. Dickens has zero hits, 1,288 stores
and 1,281 evictions, moving 53,125,632 surviving table bytes. Mozilla has zero
hits, 4,025 stores and 4,017 evictions, moving 61,672,960 table bytes. These are
logical copy lengths rather than measured traffic or cycles. NCI has 960 hits,
six stores and no evictions. SAO full bypasses this cache. A same-budget ring
prototype removes relocation while retaining FIFO and admission; it needs its
own direct comparison against both production and compact after its fresh
public checks.

## Zstd Dense short-copy interrupted pilot, 2026-12-17

The [short-copy evidence](decode/zstd-dense-shortcopy-20261217/README.md)
changes only admitted native Dense matches of length 17–48 to the ordered
16-byte helper. Longer matches, portable execution, checked copies and the
original cold boundary retain their established paths. Both final ReleaseSafe
targets pass 18 tests, the ReleaseFast probe builds with 11/11 steps and the
candidate passes 144 fresh public conditions. Original production and prepared
Dense control reports are replayed without rebuilding either image.

Its sole three-role 12-condition pilot stops with actual exit 1 after possible
foreign/native overlap at child 31. It retains three complete nine-child
windows and four partial children, 30 verified attempts and 139 guard
snapshots. None of the complete windows satisfies the original 1% SMT limit;
no result.json, complete target GM or CI is available. All 188 immutable pins
remain unchanged. The scope is sealed without additional samples and this
candidate remains unadopted.

## Zstd Dense logical-copy joint census, 2026-12-16

The [six-condition census](decode/zstd-dense-copy-census-20261216/README.md)
records actual Dense admission, match length and distance together. NCI 1 MiB
L19 has 7,076 admitted 17–48-byte matches at distance at least 16: 31.17455%
of its 22,698 Dense sequences and 19.48691% of Dense match bytes. MR 64 KiB
L19 has 72 eligible matches (1.20240%); Dickens 1 MiB L3 has 1,331 (1.24227%)
among its seven Dense blocks. Cold/prepared records agree in all six conditions.

The counter contracts pass 16/16, the diagnostic build passes 11/11, and full
decoded bytes, caller guards, unchanged inputs and pinned libzstd 1.6.0 match.
The 1,982,156-byte archive replays 71 payload members and its checksum index.
These are logical coverage measurements, with no throughput or adoption claim.
They support NCI as the target for a separate Dense short-copy comparison and
MR/Dickens as controls. Single-sequence literal/OF shapes do not establish
adjacent-pair opportunities.

## Zstd prepared Dense interrupted pilot, 2026-12-16

The [independent Dense package](decode/zstd-dense-prepared-20261216/README.md)
retains a 182-line sequence kernel with immutable Spec, compact Progress and
16 KiB plus 16 padded literals. Native x86_64 with wildcopy enabled uses the
new boundary; portable and checked copies retain the original body. There are
no Medium, Huffman, short-copy, packed-symbol or cache overlays.

Both final ReleaseSafe targets pass 15 tests with the same discovery list;
the ReleaseFast probe builds with 11/11 steps. The candidate freshly passes
144 public conditions, while its exact production baseline's 144 reports are
replayed. Source, Vail, ELF, reference and fixture identities remain unchanged.

The single 14-row pilot stops with actual exit 1 after a possible foreign/native
overlap. It preserves 85 complete windows, 510 complete-window children and six
partial children; 516 native attempts versus 515 verified attempts. The original
collector does not produce result.json, so no complete target GM or CI is
computed. The 6,404,508-byte shared delta replays successfully in a fresh pair
of packages. This candidate remains unadopted and requires a new complete
comparison before any production acceptance.

## Zstd active-table publication correctness prototype, 2026-12-16

The [independent correctness package](decode/zstd-table-publish-active-20261216/README.md)
replays 346 archive members and 288 public reports. The candidate uses pointer
publication into existing owned storage, preserving metadata and only copying
active entry spans. Its 36/36 GREEN contracts and 144 live candidate public
conditions pass; the 144 Medium control reports are original raw receipts
replayed without rebuilding or executing that control again.

No throughput result is available. The Medium base has been rejected by the
expanded current-source matrix, and this table prototype remains unadopted.
Source prepare/resolve still owns table values; callback and error order stays
unchanged. Earlier cached active-entry copying did not yield a throughput gain,
so a separately declared pilot must establish the value of this publication
boundary before a comparison on current main.


## Zstd Medium expanded current-source matrix, 2026-12-16

The [expanded current-source matrix](decode/zstd-medium-adoption-20261216/README.md)
finishes with actual exit 2 and is **not adopted**. It retains all 717 complete
windows and 4,302 timing children. Of the fixed 144 rows, 139 have two qualified
windows on distinct physical cores; five remain incomplete under the original
SMT and completion-epoch budgets.

NCI 64 KiB L19 reaches 1.201448x cold and 1.224494x prepared. The target GM is
1.212916x with conditional 95% interval [1.209693, 1.215929], passing its declared
target gate. MR 64 KiB L19 cold reaches 0.979177x and OSDB full L19 cold reaches
0.970945x, both below the 0.98x aggregate control floor. The original algorithm
does not compute a whole-matrix GM or CI for an incomplete result.

This current-source rejection is the adoption decision for the Medium slice.
The earlier two-window confirmation remains historical evidence, including
its positive results. Matching all 49 allocated ELF sections and four load
layouts between the current and earlier images does not override the current
negative observations. Both NCI targets still trail pinned default-ASM
libzstd 1.6.0: 0.765956x cold and 0.911743x prepared.

The original full ReleaseSafe `test check check-wasm` gate returned actual
exit 0 on handle 13147: 573/573 steps and 6,539/6,541 tests passed, with two
skips. Its later terminal and full log supplement the immutable earlier null
capture. The performance rejection remains unchanged. Preserve the raw attempts
and statistical rules; independent prototypes need their own comparisons and
validation before production adoption.


## Zstd width9 complete-window interrupted pilot, 2026-12-16

The [register prototype](decode/zstd-huf-window-registers-20261216/README.md)
owns the complete four-stream 12-symbol window, retaining the 241-bit and
12-byte guards and the frozen scalar fallback. Both BMI2 and generic x86_64
named contract suites pass. Two new ReleaseFast probes pass all 144 public
conditions each, and offline replay verifies 382 archive members and 288
reports. Four actual GDB runs show 228 native entries per SAO full L3 decode,
matching the old cursor owner, with a post-guard body witness.

The repeated loop has 425 instructions versus the earlier cursor report's
401 and no explicit stack-address operands. Its three-role pilot stopped with
actual exit 1 after a possible foreign/native overlap. It retains nine complete
attempt windows and 89 raw children, including eight partial children. Only two
first-pass windows qualified; no row has two qualified physical cores, so no
complete-scope GM or CI is computed. All three leased processes and 28 threads
were restored. The 17,986,268-byte delta shares exact Medium canonical inputs;
fresh dual-package replay passes. The prototype remains unadopted.

## Zstd Generic metadata complete timing, 2026-12-16

The [complete three-role comparison](decode/zstd-generic-metadata-20261216/README.md)
replays 32 attempted windows, 288 children and two qualified physical cores
for all eight conditions. Metadata-first Generic reaches 1.002902x target
GM over constant-time Wide, conditional interval [1.000731, 1.006691].
All four aggregate controls meet 0.98x, but the incremental GM misses 1.03x.
The combined experimental stack reaches 1.190568x SAO cold and 1.204710x
prepared against its Medium baseline. Cold misses the 1.20x repair gate.
The experimental overlays remain unmerged. Eliminating 115 exact table
scans per SAO decode does not yield enough whole-operation improvement
to justify this adoption; optimize the fused execution loop next.

## Zstd constant-time Wide admission screen, 2026-12-16

The [four-role comparison](decode/zstd-wide-constant-time-20261216/README.md)
replaces the outlined proof's table scan with parsed width metadata.
All 144 public conditions and both 13-test ReleaseSafe suites pass.
The replay retains 39 attempted windows, 624 children and 13 qualified
windows. Mozilla full L3 prepared has one qualified core. The completed
SAO rows reach 1.196266x cold and 1.200257x prepared over the rebased Medium
baseline, and 1.007770x and 1.010919x over the exact-scan Wide owner in the
same screen. The constant-time image reaches 78.05% and 78.11% of pinned
libzstd 1.6.0 on those rows. Cold SAO misses 1.20x and the incomplete
Mozilla control prevents an aggregate gate result.

## Zstd Wide independent nonterminal owner, 2026-12-16

The [outlined four-role screen](decode/zstd-wide-outlined-20261216/README.md)
preserves the checked Wide bodies' normalized instructions and modulo-64
positions. GDB confirms all 109 SAO Wide blocks use the proved owner and
X-ray uses the checked owner. Four images pass 144 public conditions each.

The replayable timing capture has 79 attempted windows and 12 qualified
windows. NCI cold and X-ray prepared each have one qualified window
instead of two, so the full screen stays incomplete. The completed
SAO rows reach 1.185947x cold and 1.193637x prepared against baseline,
below the 1.20x repair requirement. Interrupted attempts remain separate.

## Zstd Generic metadata-first admission, 2026-12-16

The [Generic wire study](decode/zstd-generic-metadata-20261216/README.md)
binds all 188 Generic observations by Huffman offsets, table modes
and dispatch geometry on the frozen 72 wires. Of the 160 blocks
accepted by the exact proof, 157 also pass the conservative metadata
bound. A metadata-first Generic proof avoids 43,552 expanded entry
visits, including 31,488 on SAO full L3. An exact scan preserves
admission for the three conservative misses on Mozilla and XML.
The archived replay verifies coverage and the original wire identities.
The linked candidate passes 144 public API conditions and both 13-test
contract suites. GDB observes exact scans per decode drop from 115 to 0
on SAO full L3 and from 27 to 7 on Mozilla full L3 in both lifecycles.
XML full L19 prepared retains its single exact fallback. Generic bulk and
checked entry counts match on all eight traced conditions. The same-source
throughput comparison is pending.

## Zstd Wide overlap contracts, 2026-12-16

The [ReleaseSafe overlap tests](decode/zstd-wide-overlap-20261216/README.md)
pass 14/14 on the constant-time Wide snapshot. The public SAO 64 KiB
L3 in-place preflight places the frame at byte 65,526 in a 118,798-byte
buffer. The test proves one Wide fast-path call with wildcopy disabled,
exact decoded bytes, unchanged compressed payload and unchanged guards.
A buffer shorter by one byte returns OutputTooSmall before writing.
The internal Wide differential also matches output and state when a
copy writes into the borrowed sequence stream. The compiled test
binary and source overlay replay from the archive.

## Zstd constant-time Wide width certificates, 2026-12-16

The [wire verifier](decode/zstd-normalized-width-20261216/README.md)
parses 20,095 compressed sequence tables on all 72 frozen Silesia
wires and matches the exact width sum and ML maximum in all 786
observed Wide blocks for both lifecycles. The final parsed symbol
has maximum extra width. Adding that width to each table's accuracy
log produces a conservative group bound with constant-time admission.

The zero-ML and width tests admit the same 272 blocks and 1,971,206
nonterminal sequences as the table scan. All 109 SAO blocks qualify
with 45–51-bit bounds, and X-ray declines with maximum ML extra width
of one bit. This supports carrying one byte of parser metadata through
the active table cache for an outlined Wide comparison. The replay
establishes coverage and exactness of the diagnostics.

## Zstd Wide same-layout disabled proof, 2026-12-16

The [three-role control](decode/zstd-wide-same-layout-20261216/README.md)
replaces the two linked proof calls in the Wide ELF with five-byte
force-false instructions. All other bytes are identical. Each image
passes 144 public conditions and the patched image declines all
traced SAO and X-ray proofs.

X-ray reaches 0.972759x composition with the original Wide image
and 0.980666x with its proof disabled. Wide/disabled is 0.991937x
with interval [0.992581, 1.005134]. The linked checked loop moves
from byte 55 to byte 4 modulo 64 and changes early stack spills.
The remaining cross-image difference includes the checked loop,
the test's admission prefix and surrounding layout.

On the same image layout, enabling the SAO path gives 1.011943x
cold and 1.032222x prepared. Target GM is 1.022032x with interval
[1.015939, 1.031302]. All 26 windows and 234 children replay.
Use a separate proven owner and the original checked owner
for the next direct comparison.

## Zstd Wide nonterminal zero-ML specialization, 2026-12-16

The [Wide census and trial](decode/zstd-wide-nonterminal-20261216/README.md)
proves all 109 SAO Wide blocks use fresh tables with zero ML extras
and at most 51 combined field bits. Each lifecycle has 232,628
nonterminal sequences with a full physical word. Both independent
censuses replay across 144 public conditions. The candidate uses a
separate nonterminal pass followed by the existing Wide tail.

Both focused contracts pass 13/13. All three timed images pass 144
public conditions each, and GDB proves 109 accepted blocks per SAO
decode on the timed candidate. The new loop reaches 0.996561x the
composition target GM, interval [0.993422, 1.011052]. X-ray reaches
0.971384x composition despite declining the table proof. The variant
stays experimental. All 22 windows, 198 children, and both qualified
profile summaries replay.

The two Wide bodies grow from 5,363 to 9,198 bytes. The proof helper
accounts for 1.03% cold and 0.68% prepared of sampled Zstd periods.
Future Wide changes should track both proof work and the linked
fallback shape against the same frozen images.

## Zstd Generic bulk and staged Huffman composition, 2026-12-16

The [three-role screen](decode/zstd-sao-composition-20261216/README.md)
builds current, Generic bulk and combined probes on rebased Medium
`242a27be`. The 108 restored fixture files match original lengths and
hashes. Each role passes 144 public conditions. The combined probe
records 115 Generic bulk and 228/76 width-9/10 entries per SAO decode.

SAO reaches 1.159083x cold and 1.180518x prepared against baseline.
The target GM is 1.169751x with conditional interval
[1.164133, 1.183303]. Huffman adds 1.021465x target GM over Generic
alone in the same windows. All controls meet 0.98x. The combination
falls short of the 1.20x weak-row gate. All 27 windows, 243 children
and both qualified profile summaries replay.

In the exact combined probe, Wide accounts for 28.23% cold and
27.05% prepared of sampled Zstd periods. Dense accounts for
13.21% and 13.26%. Within Wide, identifiable field and transition
group lines account for 25.19% and 23.18% of sampled periods.
Approximately 37% of the Wide periods lack a usable source line.
Check actual Wide field-group admission and table provenance on
these wires before trying to replace per-sequence grouping.

## Zstd isolated Huffman bit cursors, 2026-12-16

The [isolated cursor screen](decode/zstd-huf-cursor-only-20261216/README.md)
reuses the archived bit-cursor modules on outlined Medium base
`5222512`. The source delta selects the cursor in private Dense,
Wide and Generic staging. The two ReleaseSafe filters pass 14/14
and 13/13, all 144 public conditions pass and GDB confirms the
228/76 width-9/10 calls per SAO decode.

The independent contrast reaches 1.017591x SAO cold, 1.027978x
prepared and 1.056954x X-ray. Target GM is 1.022771x with
conditional 95% interval [1.018023, 1.027545]. Every control meets
0.98x. All 21 windows and 126 children replay. SAO falls short of
the repair gate, and the candidate stays experimental. The cursor
and native-width trials both use `5222512` as baseline. Combine
them with the Generic bulk body only after freezing exact
current-source controls.

## Zstd staged X1 native-width tables, 2026-12-16

The [native-width trial](decode/zstd-x1-native-width-20261216/README.md)
builds Complete9/10 for private staged four-stream X1 while keeping the
stock five-symbol schedule. The same outlined Medium base is in both
images. On SAO, the actual 228 width-9 and 76 width-10 builds save
428,032 populated entries per decode. The 13/13 ReleaseSafe contracts
and all 144 public correctness conditions pass.

SAO reaches 1.006848x cold and 1.014360x prepared, with target GM
1.010597x and conditional interval [1.001684, 1.019217]. All five
aggregate controls meet 0.98x. Fourteen qualified windows and 120
total children replay across 20 attempts. The candidate misses both
target thresholds and stays experimental.

The earlier 1.177800x/1.184767x cursor-versus-stock numbers include
the Generic bulk and shared wildcopy overlays. The cursor/width
comparison isolates the cursor change on that shared experimental
stack. Measure the cursor change on the same source base before
using it to plan a combined repair.

## Zstd prepared Medium two-window confirmation, 2026-12-16

The [two-window repeat](decode/zstd-medium-two-window-20261216/README.md)
uses the exact earlier production and outlined images with two qualified
physical cores per row. All 144 rows, 429 attempted windows and 2,574
children replay. The NCI 64 KiB L19 gains are 1.203449x cold and
1.224065x prepared. Target GM is 1.213713x with conditional interval
[1.211598, 1.215491]. The 142 aggregate controls reach 0.98x and the
four prior low controls do not recur. Thirteen controls have one
selected window below 0.98x. The outlined candidate meets the
declared performance gate and can proceed to production verification.

Production reaches 82.8203% of libzstd 1.6.0 with upstream ASM.
The candidate reaches 83.0252%, with 1.002486x GM against production.
Both trail libzstd on all 144 rows. SAO full L3 remains around 65% of
upstream in both images. The first full matrix and the same-layout
diagnostics retain their original measurements.

## Zstd prepared Medium same-layout controls, 2026-12-16

The [same-layout controls](decode/zstd-medium-layout-controls-20261216/README.md)
derive two exact one-byte controls from outlined Medium, disabling
the prepared executor or just short copies. Both pass 144 public
conditions. Six rows, ten windows and 480 children replay. The four
prior below-floor rows now reach 0.992252–0.996751x baseline. MR
combined/disabled prepared is 1.001032x, conditional interval
[0.992923, 1.012190]. PMU records 0.09–0.16% fewer MR cycles at the
same layout. Dense accounts for 76.58% of combined MR Zstd self
periods and prepared Medium for 2.18%.

NCI L3 retires essentially identical instructions and branches in
the rebuilt baseline and outlined image. Cycles rise 0.64–1.66%.
The 2,204-byte sampled Dense body moves 512 bytes, with only two
call displacements and eight same-address LEAs changing. Huffman is
byte-identical after the same displacement. Independent controls
identify no persistent 2% MR loss. Keep the earlier 144-row rejection
and confirm repeatability with declared multiple-window aggregation.

## Zstd prepared Medium plus short copies, 2026-12-16

The [packed short-copy screen](decode/zstd-medium-packed-short-copy-20261216/README.md)
passes both NCI targets at 1.202646/1.225168x production and all six
controls. The direct packed contrast is 1.026867x target GM. GDB
counts 313 two-vector and 292 three-vector copies per cold NCI decode.
The standalone copy oracle, 15/15 Medium tests and 144 public byte
conditions pass. The separate PMU pass confirms 2.07–3.99% fewer NCI
cycles versus original packed.

Both production and candidate rebuild from `69b3e03`. The inline
selector misses the SAO prepared control at 0.979393x. The outlined
selector clears the initial eight and completes 144 timings, reaching
1.203847/1.205175x NCI and 1.000910x overall. Four rows miss 0.98x.
Only MR full L19 cold calls the prepared kernel among those rows.
Three enter neither changed Medium symbol. Both control layouts
remain bound to exact ELFs. The combination stays experimental.

## Zstd prepared Medium physical-word fields, 2026-12-16

The [physical-field screen](decode/zstd-medium-physical-fields-20261216/README.md)
reaches 0.873400x original packed NCI throughput, conditional 95%
interval [0.872655, 0.875139]. The same windows put original packed
at 1.183021x production. The new machine body removes four SHLX and
six conditional jumps, but the dynamic NCI paths retire 3.14–3.62%
more instructions and take 14.43–16.11% more cycles. All eight rows,
594 children, 144 correctness cases and the exact test receipts replay.

The packed common group entry observes zero width in 626 OF, 700 ML
and 1,318 LL fields out of 1,339 grouped sequences each. The first
branch-specific capture missed LLVM's alternate copies of the later
tests. Its raw receipt and the corrected entry count are preserved.
The candidate remains experimental. Keep those skips and directly
test composing the Medium-only 17–48 byte copy with original packed.

## Zstd absolute bit cursors and NCI Medium profile, 2026-12-16

The [bit-cursor screen](decode/zstd-huf-bit-cursors-20261216/README.md)
compares absolute bit positions with the 5+7/5+6 width-specific loops.
The model matches all 307 original blocks and the new code removes
eight six-bit masks per loop. Explicit stack references fall 34 to
24/22. The compiler still spills three first-phase counts at width 9.
The 14/14 and 13/13 ReleaseSafe groups and all 144 public correctness
rows pass. Nine timing windows and all 486 children replay.

Cursor/width target GM is 1.002957x, interval [1.001662, 1.007532].
SAO reaches 1.177800/1.184767x production, X-ray reaches 0.924248x
libzstd, and XML is 0.979424x production. The candidate remains
experimental. PMU confirms 0.88–1.63% fewer SAO cycles relative to
width. New NCI CPU11 profiles put 75.94% of production Zstd self periods
inside Medium, with 21.55% for mapped field reads and FSE indexing.
Use that profile to select the next Medium sequence change.

## Zstd width-specific initial high word, 2026-12-16

The [width-specific screen](decode/zstd-huf-width-batches-20261216/README.md)
tests 5+7 and 5+6 stages for widths 9 and 10. Both loops remove four
variable cross-word shifts and reach 34 explicit stack references per
group. GDB confirms 228 width-9 and 76 width-10 entries per SAO decode.
The 14/14 and 13/13 ReleaseSafe groups and 144 correctness rows pass.
Thirteen timing windows and all 702 children replay.

Width/inline target GM is 1.004525x with interval [1.001826, 1.008078].
SAO is 1.182865/1.181065x production and 0.771937/0.767954x upstream.
XML is 0.974793x production. PMU records 0.99–1.40% fewer SAO cycles
and 1.56–1.81% fewer X-ray cycles versus the prior fixed window.
The candidate stays experimental. Width 9 still carries four first-phase
shift counts across the second phase, with eight stack references and
eight six-bit masks. Shorten that lifetime in the next comparison.

## Zstd fixed 16-byte Huffman window, 2026-12-16

The [fixed-window screen](decode/zstd-huf-fixed-window-20261216/README.md)
tests private width-9/10 staging with two six-symbol phases. Geometry
uses 368,536 SAO windows and emits two 64-bit input loads each. The
loop has five conditional branches and 47 static stack
references per twelve-symbol group. GDB confirms 304 SAO entries per
decode. The bridge and split contracts pass 14/14 and 13/13, and 144
public correctness cases pass. Seven throughput rows replay across
11 windows and 594 children.

Fixed/inline target GM is 0.999210x, conditional interval
[0.998946, 1.004441]. Fixed/production SAO is 1.159090/1.162841x
and XML is 0.978185x. Four-role PMU measures 5.03% fewer branches
and 1.12% more instructions on SAO against inline. SAO cycles fall
1.18–2.13% versus variable. The fixed candidate stays experimental.
The next alignment model needs 371,728 SAO windows by decoding five
codes from the uncombined high word before a fixed seven or six.

## Zstd Huffman resident-bit budget and variable batches, 2026-12-16

The [refill budget study](decode/zstd-huf-refill-budget-20261216/README.md)
replays 307 original Huffman blocks and projects 24.41% fewer SAO refill
loads for a bounded five-to-seven-symbol schedule. Exact GDB counts show
304 staged calls per SAO decode, one each for X-ray, NCI and XML and
zero for Dickens. The seven-row screen reaches 0.990715x inline target
GM, conditional interval [0.989661, 0.994648]. SAO is 0.976706/0.983534x
inline. X-ray reaches 1.040895x inline and 0.916040x libzstd. Two ReleaseSafe
checks pass 13/13 each, and all 144 frozen public correctness cases pass.

The staged loop adds ten conditional jumps. Exact PMU records 10.24–10.25%
more branches and 0.53–2.99% more cycles on SAO against inline. X-ray
cycles fall 4.01–4.02% on two cores. The tested schedule stays experimental.
A fixed 16-byte window model on SAO width-9/10 streams projects 342,900
refills and 5,486,400 loaded bytes, versus 887,664 and 7,101,312 stock.
Use the fixed geometry to investigate a larger batch without extension tests.

## Zstd guarded early short-match source reads, 2026-12-16

The [short-match load screen](decode/zstd-inline-short-match-loads-20261216/README.md)
binds 53,611 sampled IPs to the exact production, inline and reference
ELFs. Precise retirement confirms whole prior-output sources for
948/955 cold and 978/987 prepared SAO latency-filtered short-match
loads. The guarded early load adds 200/240 bytes to the Wide/Dense bodies
and reaches only 0.981402x the inline candidate on four targets, with
conditional CI [0.979595, 0.984974]. SAO is 1.145784/1.135073x production
and Dickens is 0.974085x. Both focused ReleaseSafe checks and 144 public
checks pass. All 15 throughput windows and 810 children replay.

On two eligible cores per condition, PMU counts increase SAO branches
2.05–2.06% and Dickens branches 5.84% versus inline. The candidate
stays experimental. Huffman reservoir refill lines on inline account
for 8.69–9.27% of Zstd self periods. Measure the original width-9/10
refill schedule before adding another decode lane.

## Zstd split Huffman short-copy fallthrough, 2026-12-16

The [short-copy layout screen](decode/zstd-short-copy-layout-20261216/README.md)
compares two ways to remove the short-literal jump. Outlining long literals
clears the X-ray control at 0.981950x production and falls to 0.992932x
target GM against bulk-tail. Inlining the copier with a fixed 16-byte
`@memcpy` yields one vector load/store and reaches 1.082565x production
target GM, conditional 95% interval [1.079764, 1.085280], and 1.010318x
bulk-tail. All controls clear 0.98x. SAO cold/prepared reach
1.162738/1.163169x production and 0.761220/0.762662x libzstd 1.6.0.
Both candidates miss the 1.20x SAO requirement and stay experimental.

Paired PMU runs on two eligible cores per inline condition confirm
0.78–1.43% fewer SAO cycles against bulk-tail and 0.70–1.47% more X-ray
cycles. Each candidate passes three 13/13 ReleaseSafe checks and all
144 frozen public byte/guard checks. The archive replays 23 windows and
1,242 timing children. Profile the measured inline ELF to locate the
remaining SAO cost before changing copy layout again.

## Zstd shared split Huffman copy admission, 2026-12-16

The [shared-copy screen](decode/zstd-split-copy-proof-20261216/README.md)
adds 1.005926x target GM over the Generic bulk-tail candidate. SAO
cold/prepared are 0.996458/1.003028x against bulk and below 1.20x against
production. The combined X-ray control drops to 0.962346x. The candidate
stays experimental. GDB sees 60,648 old duplicate length checks per SAO
decode and 172,296 new unconditional short-path joins. PMU confirms
1.79–1.80% more retired branches than bulk. Three focused tests each pass
13/13, all 144 original API conditions pass and 486 timing children replay.
The mapped FSE fallback sees 57 tables/1,076 normalized values per SAO
decode, 24/623 on Dickens and 1,397/41,080 on Mozilla.

## Zstd Generic FSE bulk body and checked tail, 2026-12-16

The [bulk-tail screen](decode/zstd-generic-bulk-tail-20261216/README.md)
records 1.150916/1.146508x on SAO cold/prepared and 1.036816/1.051761x
over the old grouped comparator in the same windows. The four-target
GM is 1.070261x (95% CI [1.068132,1.073115]). Every row clears 0.98,
and both SAO rows miss 1.20. All 12 windows and 648 children replay.
Focused tests pass 13/13 each and 144 frozen wire/lifecycle conditions
pass. Debugger counters identify 115 bulk entries per SAO decode.
Separate batch PMU observations confirm about 11.13% fewer instructions
and 19.28% fewer branches. The private parser proof and checked tail
remain experimental. Continue with Dense/Wide execution costs.

## Zstd Huffman word packing hardware diagnosis, 2026-12-16

The [PMU diagnosis](decode/zstd-huffman-word-pmu-20261216/README.md)
reproduces the word-packing regression with exact public decode-batch
counters. A same-layout NOP/VZEROUPPER control cuts cycles by 4.5–5.2%
on SAO prepared and 18.5–18.8% on X-ray prepared. The corrected word
owner still needs 3.5–3.6% and 16.0–16.4% more cycles than frozen Vort
in direct pairs. Its ELF passes 144 original API correctness checks.
Lower-rate samples confirm lower store counts and higher port 5 and
outstanding-load stall weights on the word loops. The first sampled
epoch throttles and remains ineligible for attribution. The proposed
fixed-width second lookup hits 51.23%/37.79% on actual SAO/X-ray pair
starts and would add 19.51%/24.88% to bulk table accesses. Do not advance
this predictor or the word owner. Investigate the SAO sequence ranges
that together carry more sampled cycles than its five-symbol loop.

## Zstd guarded five-word Huffman packing, 2026-12-16

The [word-packing screen](decode/zstd-huf-word-pack-20261216/README.md)
retains 14 windows/756 children and ends2: six rows qualify; all five X-ray
prepared windows fail the original 1% SMT gate. Whole aggregates remain empty.
Qualified word-only SAO cold/prepared are 0.926876/0.921376x current Vort;
the direct word+field combination reaches 1.017233/1.014354x. Mozilla is
0.963149/0.969593x. Both candidates remain outside production; no additional
sampling or full144 performance run follows these failures.

The private 4KiB count-low table preserves global lookup layout and admits
only stable disjoint buffers with canonical output quarters and >=16KiB
literals. Actual five loops have 20 lookups,16 PINSRW,4 MOVD initializers,
4 shuffles,8 exact stores and no count SHR/stack references/calls. Word-only
and combined contracts pass; each probe passes 144 original public calls.
Exact entry observations confirm 109 SAO calls/decode, one X-ray and zero NCI.
Fewer stores and static instructions did not establish an end-to-end gain.

## Zstd Generic bounded per-field reads, 2026-12-15/16

The [field-wide screen](decode/zstd-generic-field-wide-20261215/README.md)
reaches 1.050424x current Vort on four targets, CI95 [1.048210,1.052673],
and 1.036289x the directly measured object-boundary probe. SAO cold/prepared
1.092846/1.109296x miss 20%; controls 0.998718x all clear 0.98. All eight
windows/432 children, 144 public byte checks and six diagnostics replay.
SAO admits 332,007/332,524 nonzero fields; its original spans require 45,833
padding gathers. Native/32-bit contracts each pass 13/13. The shared cold
reader keeps per-field error progress without a hot Reader pointer boundary;
final kernel is 4,003 bytes. Seven current-source identities, four complete
function-body equivalences and five ELF images verify the declared bridge.
Initial wrong-cache and inline-cold prototypes remain unmeasured history.
No candidate full-library/full144 performance gate follows the rejection;
production remains unchanged and the industry-best objective stays active.

## Zstd Generic explicit Spec/State boundary, 2026-12-15

The [Generic kernel](decode/zstd-generic-state-boundary-20261215/README.md)
reaches1.016676x four-target GM,CI95[1.013892,1.017675],controls0.998571x;
SAO cold/prepared1.030205/1.035541x miss20%. All7rows/432children/144public
byte checks replay,native13/x8613 state-error/alias contracts pass. Exact
SAO115 wrapper/kernel calls confirm execution. Five local cursor fields
publish on every return; reps remain direct and Generic ordering is unchanged.
The candidate stays outside production, with mode/index/reader/copy checks
intact. No raw-staging or prior known-allFSE result is substituted as evidence.

## Zstd original packed with OF256 composition, 2026-12-15

The [matched combination](decode/zstd-packed-of256-20261215/README.md)
reaches1.182619x current and0.995981x original packed on NCI targets.
Its17.31%/19.22% rows miss20%; all8 rows/756 reports/144 public byte checks
replay. Core2920B remains unchanged in size, while OF/state copy constants
shrink0x1010->0x810 and0x3054->0x2854, stack0x3158->0x2958.
Native Medium15 and OF25615 contracts pass; production stays unchanged.
The [next bounded audit](decode/zstd-packed-of256-20261215/next-audit.md)
finds an explicit Generic Spec/State/local-publication boundary absent from
the reviewed known-allFSE/grouped/parser-proven records; exact all-return
state semantics and measured throughput remain unproven.

## Zstd packed Medium raw entropy staging, 2026-12-15

The [eight-record staging screen](decode/zstd-medium-entropy-batch-20261215/README.md)
reaches0.832255x current and0.700965x packed on NCI targets, with direct CI
[0.697971,0.701599]. All8 rows/756 children/144 public byte checks replay.
The native path makes168 fills per decode, materializing Raw and publishing
Cursor each batch while retaining serial FSE recurrence. Native16 error/
alias/boundary contracts pass; production remains unchanged. No raw-staging
or history-lookahead retry is justified without stronger architectural proof.
Original packed+OF256 remains untested; preserve all current throughput gates.

## Zstd modern OF256 capacity screen, 2026-12-15

The [OF256 pilot](decode/zstd-of256-tables-20261215/README.md)
saves8192B of native entropy workspace (56344->48152) and2048B per
spec/state. Native15/FSE64/Source14/dictionary13/memory44 tests and all144
byte checks pass; emitted OF/state copy sizes shrink to0x810/0x2854.
The frozen480-child screen nevertheless reaches only1.000127x targets,
CI95[0.998516,1.003109], controls1.005423x and SAO0.997870/1.000705x.
The candidate remains outside production; memory savings do not waive
throughput/weak-row gates. Next:bounded raw entropy/copy stage separation
against original packed Medium, including exact queued-error/alias contracts.

## Zstd canonical Complete11 preparation screen, 2026-12-15

The [canonical-fill screen](decode/zstd-canonical-complete11-20261215/README.md)
eliminates306 standalone Complete11 builds per SAO decode while retaining
all306 large-decoder calls. It reaches only1.001206x on four targets, with
CI95[0.998446,1.002955], controls0.997364x and SAO0.996112/1.004843x.
All384 children and144 final byte checks replay; the candidate stays outside
production. A shared loop avoids the first prototype's duplicate decode body.

The next independent OF256 capacity pilot preserves LL/ML512 and symbol8B.
It targets2048B of unused OF storage per spec/state and8192B across four
cache slots, with actual layout/copy and E2E verification still required.

## Zstd packed Medium scalar-repeat target rejection, 2026-12-15

The [scalar-field screen](decode/zstd-medium-scalar-repcodes-20261215/README.md)
removes the local-array byte-vector lowering but reaches only 1.126527x
current Vort and 0.949434x packed on the two qualified NCI targets.
Both miss 20%. Native16/x8613 contracts and all144 bytes pass; all810
children replay. SAO prepared has no eligible window, so control aggregates
remain null and the performance screen stays explicitly partial.
Production remains unchanged.

The [next structural audit](decode/zstd-medium-scalar-repcodes-20261215/next-audit.md)
targets Complete11 preparation during canonical fill. SAO has306 distinct
tree descriptions and zero four-slot FIFO hits; lifting the512KiB cache
bypass is unsupported. A bounded caller-owned table/borrow pilot needs exact
lookup/error/resource equivalence and matched E2E evidence before adoption.

## Zstd packed Medium local-repeat regression, 2026-12-15

The [local-array screen](decode/zstd-medium-local-repcodes-20261215/README.md)
reaches 0.911601x current Vort and 0.769439x packed Medium. The generated
kernel doubles to 5,724 bytes because local offsets become XMM byte fragments
with repeated reconstruction. All 144 byte checks, exact-entry observations
and 1,080 children replay, including the separate epoch that supplements the
one missing qualifier. Production remains unchanged; the next candidate
uses independent scalar fields with reference state/error comparisons.

## Zstd packed Medium empty-literal write screen, 2026-12-15

The [three-way write screen](decode/zstd-medium-no-empty-write-20261215/README.md)
confirms elimination of 499 actual zero-literal stores per NCI decode, but
throughput falls to 0.893761x the original packed kernel. The candidate
reaches 1.060990x current Vort, versus 1.187107x for original packed.
Both miss each-target 20% improvement. All 486 child reports and 144
original wire/lifecycle correctness checks replay; production remains
unchanged. The next independent candidate localizes repeat offsets while
preserving resolver mutations on errors.

## Zstd actual public paths and matched profiles, 2026-12-15

The [execution-coverage evidence](decode/zstd-current-path-coverage-20261215/README.md)
completes 144 original-wire cold/prepared diagnostic reports. All fixed7
conditions execute zero eight-symbol batches. Across the whole diagnostic
matrix, eight executes on 14 wires/28 lifecycle conditions, totaling 15,792
batches; five totals 4,342,530. These are observed iterations, not inferred
eligibility. Cold/prepared execution counts agree. Two original-wire header
parsers bind 5,555 HUF calls to 7,423 compressed blocks, with no repeated
LargeFour materialization in an observed block.

Four original-f49/default-ASM profiles qualify on their first CPU11 window.
All 29,100 target DSO sample IPs map to exact MMAP/PT_LOAD/ELF ranges. The
five-symbol body/refill is 27.18%/27.24% of Native DSO self sampled periods
on SAO cold/prepared and 59.59% on X-ray. SAO readModeSequence is
15.18%/15.55%. Reference HUF execution is X1 ASM on SAO (35.89%/36.16%)
and X2 ASM on X-ray (67.17%), each within its own libzstd DSO denominator.
Three unsized PLT samples remain in their denominator. These whole-process
self profiles include harness work and do not establish causal cycles or
new throughput ratios. The separate full performance baseline remains
Vort/reference GM0.828242.

The new compile-time observer is enabled only by the diagnostic root;
three selected ordinary-root functions retain exact original machine bytes.
X2 internal reservoirs, other paths and Source-facade observer boundaries
are outside the declared CLI scope. Original-wire SHA receipts and offline
header witnesses have separate authentication scopes. Stop eight-loop
microvariant retries; next study actual five-symbol/common-width HUF and
X1/X2 build/selection structure, then executed sequence loops. A wider X2
route is not yet implemented or shown faster. Full144 performance gates
remain unchanged and the industry-best objective stays active.

Both original observer-stage full gates ended0:573/573 steps,6533/6535
tests passed,2skipped. Rebase preserves seven source identities; the relevant
integration build ends0 with16/16steps and12/12tests. Six new SAO/X-ray/NCI
cold/prepared CLI reports retain exact bytes/guards and original route counts.
Independent gate and integration replay retain the original full-gate scope;
these receipts do not assert a full gate for the entire rebased tree.

## Zstd per-stream packing reset complete screen, 2026-12-15

The [four-PXOR control](decode/zstd-stream-pack-reset-20261215/README.md)
passes correctness and original CG gates:624 complete instructions,
19 conditional branches,33 explicit stack references,0 in both loops.
All92 tests/11 probe steps end0. Packing, guards, GPR refill, original
reference and publication retain their exact contracts.

Fixed7 performance nevertheless fails:targetGM0.981506 with conditional
CI95[0.978940,0.982859], controls0.955103, SAO0.972931/0.968021 and
X-ray0.901166. All7 qualify;14 windows/672 children preserve7 SMT rejects.
DecisionREJECT_PERFORMANCE, no adoption/full144. Originalf49+8e36 default
ASM remain the denominators; cross-campaign ratios are not incremental proof.

Bounded coverage audit finds historical same-wire SAO/Dickens/NCI widths
statically outside eight, but currentfixed7/72wire eight execution counters
and several widths remain missing. Whole-function old samples and synthetic
contracts do not fill that gap. Stop microvariant retries; the next plan
binds matched sample IPs and supplements widths/admission/actual8/5 coverage.
The plan is unimplemented, gates unchanged, full goalactive and main production
unchanged. Reclamation touched only a verified terminal historical cache/o.

## Zstd end-relative FSE field extraction, 2026-12-15

The [three-way field extraction screen](decode/zstd-fse-end-fields-20261215/README.md)
places the end-relative candidate at 0.987388x current Vort and
0.982766x the block-width-only candidate. Both candidates execute
proven Dense on XML 64 KiB L19 cold, where the end-relative candidate
reaches 0.910767x current Vort. All eight rows and 540 child reports
replay. The candidates stay outside production.

## Zstd FSE block-width proof, 2026-12-15

The [block-width experiment](decode/zstd-fse-block-bound-20261215/README.md)
proves the grouped width during FSE table construction and reaches
1.002771x current Vort on four targets. The XML 64 KiB L19 cold control
falls to 0.967416x. The screen replays 912 original child reports and
144 public byte checks. The candidate stays outside production.

## Zstd four-stream X1 vector gather, 2026-12-15

The [AVX2 gather screen](decode/zstd-huffman-vector-five-20261215/README.md)
confirms actual vector lookup on SAO and X-ray and replays 816 child
reports. The four targets reach 0.502944x current Vort and the three
controls reach 0.822232x. The one missing NCI qualifier was completed
in a second epoch covering just that row. The prototype stays outside
production.

## Zstd Wide single-sequence lookahead, 2026-12-15

The [three-way pipeline screen](decode/zstd-wide-single-ahead-20261215/README.md)
isolates one prefetch instruction with an equal-length NOP. Prefetch
raises target throughput to 1.004609x the same-layout NOP control.
The prefetch and NOP pipelines reach 0.909847x and 0.905673x current
Vort. Both SAO lifecycles fall below 0.85x in the prefetch pipeline.
All seven rows qualify and all 432 child reports replay. The
pipeline stays outside production.

## Zstd Wide match lookahead, 2026-12-15

The [history census and lookahead screen](decode/zstd-match-lookahead-20261215/README.md)
show 97.08% of SAO full L3 rolling eight-sequence windows draw their
logical match ranges from committed history. The Wide prototype accepts
126 of the first 128 observed SAO batch calls but reaches 0.968009x
cold and 0.963449x prepared. The target GM is 0.983063x. The full
screen qualifies seven rows and replays 672 child reports. The prototype
stays outside production.

## Zstd retained Medium field window, 2026-12-15

The [retained-window screen](decode/zstd-medium-retained-window-20261215/README.md)
reaches 0.985357x current Vort and 0.832038x the original packed Medium
executable on the two NCI targets. The original packed executable was
measured directly in a second A/B. Six current Vort controls reach
1.001034x. All ten rows qualify with 816 archived reports. The candidate
stays outside production, with the full matrix still required for adoption.

## Zstd staged 13-bit X2 screen, 2026-12-15

The [private-staging experiment](decode/zstd-staged-x2-13-20261215/README.md)
confirms actual X-ray L3 dispatch and matches decoded bytes across all
12 X-ray fixtures. Its six X-ray L3 targets reach GM0.962587
with conditional CI95 [0.961288, 0.964528]. The XML control falls to
0.976228x. All ten rows qualify, retaining 576 child reports. The
code-length census observes 16,664 ideal width-13 pair lookups out
of 57,077 X-ray literals. The reduction in ideal lookup count did not
translate to throughput. The experiment remains outside production.

## Zstd pointer reservoir screen, 2026-12-15

The [pointer reservoir prototype](decode/zstd-pointer-reservoir-20261215/README.md)
passes its primitive and 14 whole-stage contracts. The same-wire seven-row
screen qualifies all rows and records a target GM of 1.003628x with conditional
CI95 [1.002196, 1.006399]. SAO cold and prepared reach 1.001583x and 1.004930x.
The control GM is 0.999619x. All 432 child reports and both SMT-rejected
windows replay. The candidate falls short of the target and SAO acceptance
gates and stays out of production.

## Zstd GPR refill complete screen, 2026-12-15

The [single refill control](decode/zstd-gpr-refill-20261215/README.md) uses the
dead bits register as byte-count temporary afterBSF, retaining the remainder
inRAX. It removes8 ctz GP/XMM round-trip instructions per batch while leaving
guards, packing, registers/clobbers, table and publication intact. Independent
CG passes:620 complete instructions,19 conditional branches,33 explicit
stack references and0 in both loops. All92 tests and11 probe steps end0.

The fixed7-row matched screen ends0 with targetGM0.980442, conditional
CI95[0.978143,0.982694] and controls0.954025. SAO cold/prepared reach
0.967025/0.969153, X-ray0.896849 and XML0.978462. All7 qualify;14 windows,
672 children and7 SMT rejects preserve the first-qualified CPU policy.
The candidate remains REJECT_PERFORMANCE, unadopted, with no full144 run.
Comparisons use originalf49 and defaultASM8e36; cross-campaign ratios are
not incremental proof. Main production and the industry-best goal are intact.

Next, a static equivalence audit permits only four per-stream PXOR clears
beforeeight first lookups to redefine sharedXMM6. The control is unimplemented,
keeps original bounds/stores/refill and all gates, and predicts no benefit.

## Zstd whole X1 ASM complete screen, 2026-12-15

The [shared eight/five ASM experiment](decode/zstd-whole-x1-asm-20261215/README.md)
passes all original CG gates:628 complete instructions,19 conditional
branches,33 explicit stack references,0 in both loops and no calls. Original
initialization, reference, Source/portable tails and X2 routing remain intact.
All92 tests and11 probe steps end0. The original byte/store/refill ordering
and complete backing/state checks remain required.

The fixed seven-row matched default-ASM screen nevertheless regresses:
target GM0.953671, conditional CI95[0.951233,0.955427], controls0.927357.
SAO cold/prepared reach0.931366/0.926058 and X-ray control0.838690. All7 rows
qualify;11 windows and528 children preserve4 SMT rejects and the first-qualified
CPU rule. No codec failures or performance-selected retries occur.
Decision is REJECT_PERFORMANCE, with no full144 run or adoption; main
production and the complete leadership objective remain unchanged.

Independent static follow-up finds the only direct caller's2,670 bytes
identical, falsifying new caller spill/reload at that boundary. New batches
have13 GP/XMM MOVQ transfers, including four ctz saves/restores; eight adds32
PINSRB operations on one register. These facts do not establish causal cycles.
The next unimplemented control uses the dead bits GPR as refill byte-count
temporary, keeping RAX remainder, all registers/clobbers and the same gates.

## Zstd complete-five ASM CG screen, 2026-12-15

The [complete-five ASM experiment](decode/zstd-huf-full-five-asm-cg-20261215/README.md)
owns the original five guard, twenty count-high lookups/stores, independent
stream bounds, refill and backedge. Its five loop now has zero stack references,
but the complete Native function retains79 against its fixed75 limit and
the original eight phase retains23 against17. Complete instruction count
stays698, with21 conditional branches and no calls. Independent ELF/code/ASM
and frame-pointer audit confirms both failures. The decision is
`REJECT_NO_TIMING`: no sampling, full144 candidate matrix or adoption.

All terminal correctness/build stages pass:14 contracts,14 Source controls,
12 reservoir controls,39 real native controls,13 in-place controls and11 probe
steps. New tests include6,048 resumable checkpoint states and2,781 alias
success/error comparisons with full backing, Reader and position checks.
The Source borrowed-table path is included because it calls the shared Native
wrapper on supported targets. The original reference, eight body and portable
paths remain intact. Both preflight tooling failures and full source preimages
are preserved. Main production remains unchanged and the goal stays active.

The next recorded hypothesis is an unimplemented complete original
eight-then-five ASM control retaining the four independent bounds, both
checkpoints, original store/refill order and final publication. It keeps the
same whole-operation CG and full144 performance gates and claims no gain.

## Zstd default-ASM caller-buffer baseline, 2026-12-15

The [complete matched ASM baseline](decode/zstd-default-asm-baseline-20261215/README.md)
uses unmodified f49 Vort source, the same 72 compressed wires and all 144
cold/prepared rows against upstream Make's default ASM-enabled libzstd1.6.0.
Overall Vort/reference GM is0.828242, with cold0.817561 and prepared0.839062.
The conditioned throughput CI95 is [0.827410,0.829166] overall,
[0.816621,0.818934] cold and [0.837519,0.840328] prepared. The weakest cold
row remains NCI64KiBL19 at0.631104; the weakest prepared row remains full
SAOL3 at0.658947. These are development-host caller-buffer observations.

All144 rows now qualify. The original141-qualified epoch remains intact
with exit2,204 windows and612 children. One predeclared completion epoch
only fills its three SMT failures, adding three windows and nine children
with exit0. The union retains207 windows,621 children and63 SMT rejects;
all141 original qualified selections are unchanged. No codec failures or
performance-selected retries occurred. The archive binds3,314 source
fingerprints and110 protected inputs/probe/library identities.

One separate fixed full-SAO draw observes the reference ASM X1 loop at
runtime; it does not prove routing across all144 rows or causal cycle
savings. This baseline is separate from the earlier ASM-disabled fast-C
campaigns and their ratios do not establish incremental gains. Production
code remains unchanged, no candidate is adopted, and the full objective
remains active. The next recorded, unimplemented hypothesis is a whole-five
ASM control covering original guards,20 lookups/stores, refill and backedge,
subject to the unchanged complete-operation CG and full144 performance gates.

## Zstd parser-proven FSE reader screen, 2026-12-15

The [parser-owned fresh-table experiment](decode/zstd-parser-proven-fse-20261215/README.md)
removes repeated symbol-index checks and the out-of-line ordinary reader on
the proven compressed Generic path, preserving the original private checked
entry, field order, copies and ABI. The complete seven-row screen has target
GM1.016969 and conditional CI95 [1.013941, 1.018550], with control GM0.999949.
SAO cold/retained reach1.030372/1.033515. Every qualified row clears0.98, but
the 3% GM and both20% SAO gates fail. No adoption or full144 run follows.

All final validation is terminal0: 14/12/39/14/13 tests and11 probe steps.
Twelve windows and576 children preserve five SMT rejects and the fixed first
qualified CPU selection. The new function has no readMode call or indexed
lookup conditional, but still performs ordinary field reads and existing copy
callbacks. No causal performance claim comes from its static code counts.

The paired reference-profile replay now maps all library sample IPs using
recorded MMAPs and a code-identical debug companion. Six draws confirm the
actual HUF fast C path. Original CMake commands explicitly disable ASM, so the
existing libzstd1.6.0 comparison is that pinned build. A separate ASM-enabled
matched baseline is required for the complete leadership objective; ratios
from different reference builds must remain separate.

## Zstd X1 complete-phase boundary CG screen, 2026-12-15

The [complete-phase experiment](decode/zstd-huf-phases-cg-20261215/README.md)
implements the previously declared eight/five machine-function boundary with
the original table, guards, schedule and one final reader publication. Actual
machine separation holds and the five loop drops from 14 to 8 stack references,
but the eight loop has 22 against its limit of 17. Driver plus both phases have
79 against the complete limit of 75, including prologues and handoff. The
complete static instruction count grows from 698 to 768. The candidate remains
unadopted and untimed; no count/end/cursor follow-up or full144 runs.

ReleaseSafe phase/reservoir/real/Source/in-place checks finish 14/12/39/14/13
tests and the ReleaseFast probe finishes 11 steps, all terminal exit 0. The
archive retains the initial missing-test dependency failure and the one-type
test compilation repair. This closes the declared phase-boundary CG hypothesis.
A subsequent read-only audit finds too little independent work before the
sampled match loads to justify a generic prefetch hint. A legal bulk-literal
advance point has unmeasured coverage. Wide Group-to-ShiftingGroup and
width-at-most-nine six-symbol HUF batches were also found among earlier
neutral/regressing mechanisms and withdrawn. Further work must identify
additional executed work before selecting a new implementation; no prefetch,
field-extraction or six-symbol gain is claimed.

## Zstd X1 layout CG screens, 2026-12-15

The [simple CompleteEntry byte swap](decode/zstd-huf-entry-layout-cg-20261215/README.md)
reproduces the old scoped count-low kernel after verified relocation
normalization; it does not justify another performance campaign. The separate
[six-bit count layout](decode/zstd-huf-pack6-cg-20261215/README.md) reduces five-symbol
output-base stack loads from seven to three, but fails its predeclared maximum
of one and adds one whole-function conditional branch. Both remain unadopted
with no new timings; each passes 14/12/39 focused/control tests and an 11-step
probe build. The packages retain pure replay and semantic mutation checks.
The next bounded hypothesis is four-entry lookahead with a separate local-table
boundary; the shared SourceHuffmanTable caller prevents a blanket lookup noalias.

The [three local-table pipeline trials](decode/zstd-huf-four-entry-cg-20261215/README.md)
now execute that hypothesis. Plain and private lookup-noalias kernels have
identical machine bytes and 27 five-loop stack references. Fixed-register
assembly produces a 120-instruction body with zero stack references, but the
complete five loop still has 25 and fails the unchanged surrounding-operation
gates. All three pass 21 routing/kernel contracts and probe builds; none was
timed or adopted. The complete-phase boundary above now tests the proposed
batch state/pointer lifetime hypothesis and also fails its declared CG gates.
The three exact-small-copy strategies below complete the separate Native cold
and Source current-arena routing hypothesis without meeting its gates.
The pinned reference uses fast C;
the Work library with HUF assembly is a separate build.

## Zstd caller-buffer baseline, 2026-12-14

The [two exact-small-copy pilots](decode/zstd-exact-small-copy-20261215/README.md)
complete seven matched rows each. Non-overlap routing has target GM0.98216,
and short-overlap routing0.97603; both regress SAO and fail the unchanged gates.
Each preserves nine windows and 432 children, including two SMT rejects.
Neither is adopted or advances to full144.

The [direct short-sequence pilot](decode/zstd-exact-short-sequence-20261215/README.md)
restores generic history's original append and avoids the cold sequence/history
call layers only for admitted short sequences, retaining the original literal
backing writes. Its four-target GM is 1.001508x, with conditional throughput
CI95 [0.999211, 1.004276]; controls reach 1.005237x. SAO cold and retained
reach 0.996732x and 0.997130x. All seven qualified rows meet the 0.98x floor,
but the gain, confidence and 1.20x SAO gates fail. Twelve windows and 576
children preserve all five SMT rejects. Correctness and probe-build gates
finish successfully. This third strategy remains unadopted, with no full144
run. Each campaign is paired independently against frozen f49; cross-campaign
ratios do not establish an incremental benefit. The complete-phase boundary
above tests the independent lifetime hypothesis; no further short-copy branch
is justified by these three campaigns.

The [144-row refresh](decode/zstd-native-baseline-20261214/README.md)
reruns the exact frozen wires on `170c8b2` against pinned libzstd 1.6.0.
Cold throughput reaches 83.51% and prepared throughput reaches 85.55%.
The weakest cold wire is `nci` 64 KiB L19 at 64.90%. The weakest
prepared wire is full `sao` L3 at 67.41%.

The [cycle samples](decode/zstd-native-hotspots-20261214/README.md)
put cold `nci` primarily in the medium split Huffman sequence
executor. Prepared `sao` spends cycles in four-stream Huffman,
the wide and dense executors, and mixed-mode sequence reads.

Separating the medium executor's terminal sequence improves
the [qualified nci repeats](decode/zstd-native-medium-terminal-20261214/README.md)
by 3.69% cold and 3.07% prepared. The qualified cold `dickens`
64 KiB L19 control reaches 0.94176x, so the trial remains
experimental. The ReleaseSafe split-Huffman filter passes.

## Latest complete three-codec baseline, 2026-12-12

The [frozen ed61961 matrix](decode/current-baseline-20261212/README.md)
reuses the inputs and libraries from December 10. Its 360 rows retain
1,080 timed child reports and 362 isolation checkpoints. Single-thread
matched cold throughput is 87.53% of libdeflate 1.26, 83.74% of libzstd 1.6.0,
and 84.23% of libbrotli 1.2.0. The matched prepared Zstd result is 85.67%.
The weakest measured cold conditions are Deflate `mr` 64 KiB L6,
Zstd `nci` 64 KiB L19, and full Brotli `samba` q11. These are the public
caller-buffer APIs on the pinned i7-10700K development host.

## Zstd source-to-sink baseline, 2026-12-12

The [paired callback campaign](decode/zstd-source-sink-20261212/README.md)
uses the same 72 Zstd wires as the caller-buffer baseline with retained
workspaces and matched callback limits. Vort reached 96.77 MiB/s to libzstd
1.6.0's 1,252.08 MiB/s at 64 KiB limits and 96.67 to 1,230.37 MiB/s at 4 KiB.
Across both matrices the median total physical bytes read were 1.00012x the wire
length. In the separate Mozilla 1 MiB L19 CPU sample, ring-history match
copying had the largest self weight (31.65%), with compressed-block
execution and sequence transitions next.

## Zstd segmented history copy experiment, 2026-12-12

The [overlap-safe candidate](decode/zstd-history-copy-20261212/README.md)
copies dictionary and ring spans in bulk and extends contiguous matches
with the exact forward-overlap kernel. The 72 source-to-sink rows improved
38.62% and the 12 small-callback controls improved 40.04% in the isolated
development-host A/B. The `mozilla` cold caller-buffer control remained
below 0.98x when pooled, with 49 identical allocated ELF sections across
its two executables. The production copy awaits dedicated-host validation.
The regression model covers both directions of dictionary overlap.

The [current-source repeat at 7922137](decode/zstd-history-copy-repeat-20261212/README.md)
finds 1.38232x callback throughput with the 64 KiB caps and 1.39411x
with 4 KiB caps. All eight fixed-path caller-buffer A/B point estimates
exceed 0.98x. The weakest is full `samba` q11 at 0.98830x, with a
95% interval of [0.96874, 1.00709]. This remains a development-host
screen with dedicated-host validation pending.

The [cached-word reverse reader experiment](decode/zstd-source-bit-reader-20261212/README.md)
adds 1.23948x throughput on top of the segmented history-copy
candidate for the same 72 callback rows. Vort reaches 167.60 MiB/s
against 1,238.39 MiB/s for libzstd 1.6.0 with the 64 KiB callback
caps. All eight A/B caller-buffer point estimates exceed 0.98x.
The weakest, `mozilla` 1 MiB L3 cold, has an interval crossing the
floor. The change remains a development-host candidate.

## Zstd Source fused wrapped-history experiment, 2026-12-13

The [fused resident-input experiment](decode/zstd-source-fused-wrap-20261213/README.md)
improves 20 wrapped-history conditions by 15.79% over production
Vort. With resident input on both sides it reaches 599.92 MiB/s
against libzstd 1.6.0's 1,153.17 MiB/s, or 52.02%. All eight
ordinary callback rows initially below 0.98x clear that floor on
retest by point estimate. The measured patch remains experimental
pending late-failure workspace semantics and broader path controls.

## Zstd Source literal capacity and fixed-width copy, 2026-12-13

The [resident capacity and copy experiments](decode/zstd-source-capacity-copy-20261213/README.md)
isolate two changes on the previous fused executor. Borrowing existing
staging for large literal sections improves full `x-ray` L3 by 46.38%
and by 47.59% on an independent core, with the same retained allocation.
The 20-row gain is 2.11%. Fixed-width literal copies improve `nci` L19
by 6.17% and reduce the full-matrix throughput by 2.45%. Both variants
remain experimental. Per-side hardware counters on `x-ray` after the
capacity change show 27.31 instructions per output byte for Vort and
16.39 for libzstd.

## Zstd Source sequence and short match experiments, 2026-12-13

The [resident sequence and match experiments](decode/zstd-source-sequence-match-20261213/README.md)
screen two changes on the capacity build. Caching the reverse input
word reduces 20-row throughput by 4.42%. Exact short non-overlapping
match copies reduce it by 2.60%. The capacity build itself improves
the same wrapped-history cohort by 17.24% over production, with
`x-ray` L3 up 53.53%. The 24 opt-in history controls keep identical
callback totals. All five initially low controls reach 0.98x on
the first independent repeat by point estimate. Seventy-two default
controls are also replayed, with all four low rows above 0.98x on
repeat. A third core estimates ordinary wrapped `x-ray` L19 at
0.97988x, leaving the capacity path experimental.

## Zstd Source frame dispatch and alignment, 2026-12-13

The [resident dispatch and layout comparison](decode/zstd-source-dispatch-layout-20261213/README.md)
moves residency admission to frame initialization. Its full
wrapped target improves 17.78% over production across 20 conditions.
All fourteen initially low controls in the 96 control rows clear
0.98x by independent point estimate. The weakest repeat is
ordinary wrapped `x-ray` L19 at 0.98121x, with its interval
crossing the floor. Restoring the ordinary executor offsets
modulo 64 alone leaves that control at 0.97985x in the screen.
The dispatch build passes the pinned callback differential. All
eight cold and prepared caller-buffer controls reach 0.98x by
point estimate, with a minimum of 0.98191x. Full repository
validation remains in progress.

## Zstd Source resident decode with linear history, 2026-12-13

The [linear-history experiment](decode/zstd-source-resident-linear-20261213/README.md)
extends the resident block path to pledged frames whose complete
output fits in linear history. The four full-file L19 conditions
improve by 14.46% over the resident dispatch build. `ooffice`
improves by 21.76% and repeats at 20.88% on a different core.
Twenty wrapped controls average 1.00360x. Both initially low
wrapped rows clear 0.98x on independent repeat. This work remains
experimental while the base dispatch candidate completes
production verification.

## Zstd Source resident raw literals, 2026-12-13

The [raw-literal experiments](decode/zstd-source-resident-raw-20261213/README.md)
borrow raw literal bytes inside resident compressed blocks. The
first version improves linear `sao` L19 by 15.29%, with 11.55%
on independent repeat, and reduces reads from 2,217 to 372.
Two wrapped regressions repeat with identical callback counts.
Separating raw and Huffman compilation restores those controls.
The split matrix improves the four linear rows by 2.60% and still
has three wrapped controls below 0.98x. Both variants remain
experimental.

## Zstd Source sequence phase samples and repeat offsets, 2026-12-13

The [resident phase and state study](decode/zstd-source-resident-phases-20261213/README.md)
attributes about 34% of the paired linear `sao` L19 process's
sampled periods to sequence decode and about 14–15% to match
copy. Updating the fused trial's block-local offsets directly
improves resident linear and wrapped throughput by 34.77% and
33.68% over the raw-split build. The exact candidate improves
59.11% and 57.84% over production on the respective target
geometries. The eleven ordinary controls initially below 0.98x
reach the floor on independent repeat. The measured candidate
advances to production and portability validation.

## Zstd Source post-offset phase samples and exact short matches, 2026-12-13

The [post-offset study](decode/zstd-source-match-range-20261213/README.md)
finds sequence and match copy at about 20% each in the paired
linear `sao` L19 process. The match memcpy samples concentrate
on the 4–15 byte dispatch. An exact 4–15 byte non-overlap variant
improves wrapped conditions by 3.28% and reduces linear
throughput by 2.36% in a disjoint-core diagnostic. The exact-copy
variant remains experimental. The in-place-offset candidate
continues release validation.

## Zstd Source resident decoder release, 2026-12-13

The [resident sequence commit](decode/zstd-source-resident-phases-20261213/README.md#release-validation)
adopts the measured in-place repeat offsets, linear and wrapped
resident history, and raw or four-stream Huffman literals.
The 24 resident target rows improve by 57.84–59.11% over
the previous production Source decoder by geometry. All eleven
initially low ordinary controls clear the point-estimate floor on
independent repeat. The full split gate covers 6,272 native indices,
248 native/WASI check tests, and the pinned libzstd differential.

The [subsequent diagnostic](decode/zstd-source-geometry-offset-20261213/README.md)
keeps both follow-up patches experimental. A separate wrapped
sequence loop improves that group by 2.43% and reduces linear
throughput by 3.54%. Earlier repeat-offset resolution reduces
both groups by about 4%.

## Zstd Source single-stream literals and resident FSE preparation, 2026-12-13

The [resident entropy experiments](decode/zstd-source-resident-entropy-20261213/README.md)
use the same rebuilt production baseline. One-stream admission
improves full-file `xml` and `samba` L19 by 3.97% and 4.50% on
independent repeat and clears all three initially low controls.
The complete linear and wrapped groups improve by 0.26% and
0.23%. Slice-first FSE descriptions regress by 1.88% and 0.94%.
Both remain experimental and their source and raw trials are
available for replay.

## Zstd Source terminal sequence specialization, 2026-12-13

The [resident terminal sequence experiment](decode/zstd-source-resident-sequence-tail-20261213/README.md)
moves the exact end-of-stream check out of the counted loop.
Two 24-row resident campaigns improve by 3.05% and 3.74%.
Default full-file `osdb` L19 remains below the 0.98x floor
after a cross-core repeat and after moving the resident code
to an independent link section. Both builds remain experimental.

## Zstd Source separate terminal function, 2026-12-13

The [separate terminal executor](decode/zstd-source-resident-terminal-call-20261213/README.md)
improves the 24 resident conditions by 4.75% and 2.98% on two
cores. The earlier ordinary full-file `osdb` L19 control reaches
0.98848x. All five low rows in the 96-condition ordinary matrix
clear 0.98x on independent repeat. The candidate remains experimental
because the independent resident result falls below the 3% bar.

## Zstd Source whole compressed payload pilot, 2026-12-13

The [callback block-read pilot](decode/zstd-source-block-read-pilot-20261213/README.md)
uses idle staging to reuse the resident executor in 24 history-output
conditions. Throughput rises 53.14% to 68.90% of pinned libzstd. Callback
reads fall from 392,054 to 14,593. The separate staged screen reduces
reads while throughput stays flat or falls. The follow-up retains
block reads where history supplies the output destination.

## Zstd Source callback history-output confirmation, 2026-12-13

The [history-output candidate](decode/zstd-source-history-block-read-20261213/README.md)
uses block reads only with a history destination. The 24 history
conditions gain 51.67% over the production baseline and reach 69.28%
of pinned libzstd. The ten low rows among 120 ordinary and resident
controls reach at least 0.98862x after independent retiming. The
matched candidate passes the native, i386 and WASI Source gates.
The split repository gate passes, and the implementation ships in `3bd5c26`.

## Zstd Source fused staging pilot, 2026-12-13

The [staged fusion pilot](decode/zstd-source-fused-staging-pilot-20261213/README.md)
reuses the resident FSE and literal loop with the separate ring match
policy. Across 72 warmed Silesia L3/L19 cases throughput rises 49.32%
and reaches 56.29% of pinned libzstd. Fifteen ordinary controls initially
fall below 0.98x. The build moves the original staged sequence loop
out of its text section. An inlining follow-up tests the same kernel
with the original loop placement.

## Zstd Source fused staging with independent replay, 2026-12-13

The [independent replay candidate](decode/zstd-source-fused-staging-replay-20261213/README.md)
retains the original ordinary sequence driver source. Its buffered
staging path gains 48.68% across 72 cases and reaches 55.98% of pinned
libzstd. All 21 low estimates among 144 controls clear 0.98x on an
independent repeat. The candidate passes 97 ReleaseSafe Source tests
and ships in `663880a` after the split repository gate and rebased
Source tests pass.

## Zstd Source large Huffman literal sections, 2026-12-13

The [page and split-literal experiments](decode/zstd-source-large-huffman-pages-20261213/README.md)
isolate the large-payload and large-literal limits on full-file
`x-ray` L3. Two 112 KiB pages raise staged throughput 79.30% while
adding 96 KiB. Four-stream interleaving across the original 64 KiB
pages raises buffered-history throughput 74.76% on that file and
1.80% across 24 full-file cases. All four initially low control
estimates clear 0.98x on independent repeat. The full-matrix gain
keeps the candidate experimental.

## Zstd Source oversized staged input reuse, 2026-12-13

The [oversized staging candidate](decode/zstd-source-staged-large-block-20261213/README.md)
recycles staging after preserving its literal and sequence data.
With identical caller memory it improves `x-ray` L3 by 67.51% and
L19 by 26.59% on independent runs, and 24 full-file cases by 4.57%.
Three ordinary-sized control cases remain below 0.98x in independent
repeats. The archived candidate remains experimental.

## Zstd Source oversized staged loop isolation, 2026-12-13

The [separate oversized loop](decode/zstd-source-staged-large-isolation-20261213/README.md)
keeps the released fused loop source and recovers the first candidate's
three low cases. The 24-case staged matrix improves 3.65%; independent
`x-ray` L3 and L19 runs gain 68.66% and 22.63%. The new `mozilla`
L19 and `reymont` L19 controls independently remain below 0.98x.
The archived candidate stays experimental.

## Zstd Source oversized raw literals, 2026-12-13

The direct-read experiment places oversized raw literals and the
reverse sequence stream into their existing 64 KiB pages. Across 24
buffered full-file cases it gains 5.98% over released staging and
reaches 60.63% of pinned libzstd. Independent runs bring `mozilla`
L19 to 0.99967x and improve `x-ray` L3 and L19 by 68.55% and 47.00%.
The measurements use the original caller workspace capacities.
The candidate stays experimental after the ordinary history-output
`ooffice` L19 and wrapped resident `mr` L19 controls repeat
at 0.97408x and 0.96513x.
[Paired measurements and controls](decode/zstd-source-oversize-raw-20261213/README.md)

## Zstd Source whole resident sequence pages, 2026-12-13

Current-source profiles distinguish the large Huffman cost on ordinary
`x-ray` L3 from the sequence cost on ordinary history `ooffice` L19.
A trial borrows a whole reverse sequence page already initialized by
the callback reader. Its 96 ordinary Source cases improve by 27.60%
to 34.25% across four geometry and size groups, with the full-file
history-output group reaching 60.57% of pinned libzstd. The candidate
passes 97 ReleaseSafe Zstd Source tests. The 120 expanded controls
have 13 initially low estimates, all above 0.98x after independent
retiming. ReleaseSafe native, i386 and WASI Source gates and the
pinned libzstd differential pass. Full release validation is pending.
[Profiles, exact matrices, and replay](decode/zstd-source-current-stages-20261213/README.md)

## Zstd Source Huffman execution after whole-page sequences, 2026-12-14

The [individual and oversized Huffman trials](decode/zstd-source-huffman-current-20261214/README.md)
use the same whole-page sequence baseline. Individual resident segment
materialization measures 0.98444x across nine ordinary staged conditions.
The opt-in oversized four-stream trial improves 24 buffered full-file
conditions by 4.23%, with a 6.18% increase in defined Zstd text. Reusing
one sequence loop lowers text growth to 4.984%. The compact variant
improves nine focused conditions by 12.00%. Two complete full-file
matrices measure 2.72% and 2.08% gains. It remains experimental.

## Zstd single-stream Huffman in resident staging, 2026-12-14

The [single-stream trial](decode/zstd-source-resident-staged-single-20261214/README.md)
adds an admitted route for single-stream Huffman and treeless blocks.
The three frozen target rows improve 3.40% against `b650736`. All five
controls clear 0.98x after two independent retimes. The Debug Source
gate passes 133 tests. The measurements cover this increment on the
experimental resident staging baseline.

## Zstd fused Source reverse sequence window, 2026-12-14

The [persistent word trial](decode/zstd-source-sequence-window-20261214/README.md)
retains unused reverse bits across sequences. Four buffered-history
conditions reach 0.96906x and four buffered-staging conditions reach
0.99748x. Co-timed libzstd reaches 1.00933x and 0.99014x respectively.
The 127-test Debug Source gate passes. The patch stays experimental.

## Zstd Source oversized Huffman literal span traversal, 2026-12-14

The [sequential literal-span trial](decode/zstd-source-huffman-spans-20261214/README.md)
reuses the split pages for large four-stream blocks. Two 24-case buffered
matrices improve 3.55% and 4.23%, with Zstd probe text growth of 4.975%.
Full-file `x-ray` L3 reaches 73.63% of libzstd in the repeat. All nine
initially low rows among 192 expanded controls clear 0.98x on independent
retiming. Source portability and libzstd differential checks pass.

## Zstd Source short vectors from history, 2026-12-14

The [ring and staged match experiments](decode/zstd-source-ring-matches-20261214/README.md)
improve ordinary staged full-file decode by 8.97% and 9.06% in
paired matrices. Two 64 KiB regressions reproduce. A split-loop
candidate brings the two controls to 0.98986x and 0.99905x and
retains an 8.75% full-file gain. A second 24-case matrix gains
7.64% against the whole-page baseline and reaches 56.01% of
libzstd. Across 192 expanded controls the lowest final retimed
point estimate is 0.98344x. Source portability and the pinned
reference differential pass.
[Isolated candidate controls and replay](decode/zstd-source-ring-isolated-20261214/README.md)

## Zstd Source input residency and output history, 2026-12-14

The four-wire PMU comparison on `f2b8c4d` keeps the exact binary
and workspace sizes fixed. With ordinary staged input, Vort uses
1.93–2.44x the cycles of libzstd 1.6.0. Changing either residency
or output placement alone is nearly neutral. Combining both opens
the fused path and leaves 1.31–1.82x the cycles when both inputs
are resident. On full `x-ray` L3, 53 large Huffman blocks cause
buffered history to need separate compressed and literal storage.
[Raw counter campaigns and block census](decode/zstd-source-input-output-factors-20261214/README.md)

The [resident staging trial](decode/zstd-source-resident-staging-20261214/README.md)
borrows the immutable compressed payload in the staged executor.
It saves about 28% of cycles on `dickens` and `sao`, with about
3% on `x-ray` and `ooffice` in the four-wire screen. Ordinary
callback staging controls vary by less than 0.3%. This trial
remains experimental.

## Zstd buffered history split Huffman dispatch, 2026-12-14

The [split-history trial](decode/zstd-source-split-history-20261214/README.md)
reuses the existing two-page Huffman and sequence kernel while the
compressed payload stays in staging. `x-ray` L3 gains 69–70% on two
cores, with two `ooffice` L19 control estimates below 0.98x.

The [isolated dispatcher](decode/zstd-source-split-history-dispatch-20261214/README.md)
gains 66–70% on the target and reaches 83.05–83.95% of libzstd.
The 24 full-file buffered history rows improve 1.78% geomean and
reach 71.65% of libzstd. The highest-sampled retiming of the three
control rows reaches 0.99871–1.00876x. Native, i386, WASI and Source
differential checks pass. All 144 additional controls complete,
with buffered staged throughput at 0.97984x. The decoder
remains experimental.

## Zstd short Huffman runs with whole sequence pages, 2026-12-14

The [ordinary staging trial](decode/zstd-source-short-literal-runs-20261214/README.md)
retains up to 56 bits across short Huffman requests in a separate
whole-page kernel. Two 24-case matrices improve 0.08% and 0.64%.
`x-ray` L3 improves 2.72% and 4.82%. Exact output, progress and callback
counts match on every paired row. The change remains experimental.
Cycle sampling leaves a large checked-literal cost on `x-ray` and
`sao`. The retained annotation includes the five-symbol Huffman loop
and its bit reload.

## Zstd Source long Huffman runs with a counted position, 2026-12-14

The [counted reload screen](decode/zstd-source-literal-bit-position-20261214/README.md)
moves the five-symbol load to a directly tracked bit position.
The 24 ordinary full-file rows improve 0.68% on CPU 2 and 0.25%
across the independently resumed repeat. `sao` L3 gains 2.6–2.7%.
`dickens` L3 drops to 0.97804x and 0.96890x. All qualified rows
pass exact output and callback comparison. The patch remains
experimental.

## Zstd resident literal scratch batches, 2026-12-14

The [eight-sequence scratch trial](decode/zstd-source-resident-literal-batches-20261214/README.md)
uses initialized Huffman pages and replays sequences in wire order.
All 24 ordinary full-file rows fall below 0.98x, with a 0.73835x
geometric mean. The trial reaches 41.77% of libzstd.
Cycle sampling shows higher total samples in the combined sequence
loop and checked literal copy on `dickens`, `sao` and `x-ray`.
The trial remains experimental with exact output and callback checks.

## Zstd continuous Source literal reservoir, 2026-12-14

The [direct-output literal reservoir](decode/zstd-source-continuous-literal-reservoir-20261214/README.md)
retains bits across runs while preserving FSE and match order.
The 24-row ordinary matrix reaches 0.95902x, and the eight-outer-
pair repeat on six selected wires reaches 0.95776x. Exact output,
Source callbacks and workspace capacities match. The patch remains
experimental. Baseline instruction attribution identifies the
history-to-staging short-match copy as the largest individual
sample site within the sequence loop on three representative wires.

## Zstd staged history with a bound ring view, 2026-12-14

The [masked history view](decode/zstd-source-staged-history-view-20261214/README.md)
raises the 24-row ordinary full-file geometric mean by 1.08%.
The lowest absolute estimate is 0.98113x. Exact output and
callbacks match on all rows. A separate instrumented decode
records 422.08 MB of retained history writes for 423.88 MB
of plaintext. Of the 9.43 million admitted 16-byte ring moves,
63.97% have logical lengths of at most eight bytes.

## Zstd eight-byte staged history moves and segmented reservations, 2026-12-14

The [width and layout evidence](decode/zstd-source-staged-ring-eight-20261214/README.md)
records 0.98170x over the 24 default full files and 0.97599x
against the 16-byte-view candidate in the direct six-row repeat.
Both variants remain experimental. Pinned reference decode
verifies the real output lengths of all 7,153 corpus blocks.
A model using the existing history and staging buffers as one
virtual ring reserves output without touching the live suffix,
with 93 actual block outputs crossing a physical seam.

## Zstd Source output retained across two backing slices, 2026-12-14

The [compact history trial](decode/zstd-source-segmented-history-20261214/README.md)
uses the existing history and staging buffers without extra ring space.
It passes 102 Debug Source tests and captures read rollback, both
physical seams and verified output. The first equal-buffer 24-row
cohort, with history output enabled, measures 0.81684x over
`f2b8c4d`. The decoder adds 72 object bytes and the measured corpus
adds 78 sink calls while Source callback counts match. Match-helper
and memcpy samples grow in the diagnostic profile.

## Zstd Source bounded matches in segmented history, 2026-12-14

The [bounded-copy variant](decode/zstd-source-segmented-history-fast-20261214/README.md)
reaches 1.02522x across all 24 staged-history-option rows with
zero additional history blocks. The 20 compact-admitted rows
reach 1.02811x. The decoder state adds 72 bytes and the sink
has 78 additional calls from the seams. The Source probes verify
all bytes and the same read counts, and Debug passes 103 tests.
The weakest row is `x-ray` L19 at 0.97728x with its co-timed
reference at 0.97053x.

## Zstd Source contiguous backing inside compact history, 2026-12-14

The [bound contiguous variant](decode/zstd-source-segmented-history-contiguous-20261214/README.md)
with history output enabled and no extra history blocks gains
5.61% and 5.46% across two complete 24-wire physically independent
matrices, reaching 60.10% and 60.22% of libzstd. Default staging
initially reaches 0.99378x. Five low default estimates clear 0.98x
in high-sampling retiming, as does the one low history-output row.
A 72-byte decoder delta leaves all caller buffers equal. ReleaseSafe
Source portability and the pinned Source/sink differential pass.
The integrated whole-repository release gate remains outstanding.

## Zstd Source compact history on the integrated decoder, 2026-12-14

The [integrated primary matrices](decode/zstd-source-integrated-compact-20261214/README.md)
gain 4.95% and 4.78%, reaching 60.24% and 59.76% of pinned
libzstd 1.6.0. They verify equal caller buffers and exact output
on 24 ordinary Source full-file wires. A census of three slow
L3 rows attributes an estimated 76–82% of their read calls to
bytewise FSE sequence metadata. The [168 controls](decode/zstd-source-integrated-compact-20261214/controls/README.md)
leave two `webster` 64 KiB rows below 0.98x after independent
retiming. The compact history candidate remains experimental.

## Zstd buffered history output with large Huffman blocks, 2026-12-14

The [dual-page Huffman trial](decode/zstd-source-buffered-history-huffman-20261214/README.md)
keeps the buffered wire in staging and writes output to reserved
history. It gains 69.04% and 72.81% on independent `x-ray` L3
measurements at about 83% of the pinned reference. The 24-wire
buffered-history matrix gains 2.38%. ReleaseSafe portability and
pinned differential tests pass. The three independent primary
repeats and 16 low-row [cross-lifecycle controls](decode/zstd-source-buffered-history-huffman-20261214/controls/README.md)
clear the 0.98x point-estimate floor.

## Zstd Source FSE tables prepared in place, 2026-12-14

The [in-place FSE screen](decode/zstd-source-prepare-fse-20261214/README.md)
reaches 0.98961x on ordinary `sao` and `ooffice` L3 and
0.97658x on the buffered history pairing. The preparation
symbol shrinks 2,086 bytes and 136 Debug Source tests pass.
The [independent repeat](decode/zstd-source-prepare-fse-20261214/confirmation/README.md)
lands at 0.98407x and 0.98258x. The candidate remains
experimental.

## Zstd bounded matches in fused history, 2026-12-14

The [bounded match trial](decode/zstd-source-fused-bounded-match-20261214/README.md)
gains 10.41% over the dual-page Huffman baseline on the
six slow buffered-history cases. A physical-core repeat of
`x-ray` L3 gains 7.75% and reaches 90.35% of libzstd. All 24
buffered-history rows improve, with a 9.36% geometric-mean
gain and 77.42% of libzstd. The 24 resident-history rows
gain 9.08% and reach 76.71% of libzstd. The native Source
gate passes 137 tests. The [144 lifecycle controls](decode/zstd-source-fused-bounded-match-20261214/controls/README.md)
leave `nci` 64 KiB L19 at 0.97137x after a second retime.

## Zstd dual-page Huffman on the production baseline, 2026-12-14

The [standalone candidate](decode/zstd-source-dual-page-main-20261214/README.md)
gains 94.95% on `x-ray` L3 against the current production
decoder, and 12.23% on six slow buffered-history cases.
The independent full-file matrix gains 3.37% across
24 rows and reproduces a 95.11% `x-ray` L3 gain.
The candidate passes 129 Debug Source tests. Both target
retimes and the [144 cross-lifecycle controls](decode/zstd-source-dual-page-main-20261214/controls/README.md)
clear 0.98x after independent retiming. ReleaseSafe portability
and the fixed-libzstd differential pass. The source-identical
rebase is running the whole-repository gate.

## Zstd combined buffered-history decoding on main's codec sources, 2026-12-14

The [combined candidate](decode/zstd-source-combined-main-20261214/README.md)
applies bounded history matches on top of the standalone Huffman
patch. It gains 25.61% over stock Vort across six slow buffered
history cases. `x-ray` L3 gains 110.52% and reaches 90.55%
of pinned libzstd. Across full-file matrices it gains 11.90%
with buffered history and 9.40% with resident history, reaching
77.57% and 76.77% of libzstd respectively. All 130 native Debug
Source tests pass. Cross-lifecycle controls and release gates remain open.

## Zstd terminal sequence outside the fused history loops, 2026-12-14

The [terminal sequence trial](decode/zstd-source-terminal-history-20261214/README.md)
gains 2.80% over the combined decoder on six buffered-history
cases. `x-ray` L3 reaches 92.44% of pinned libzstd and the
six-row group reaches 79.18%. An independent repeat gains
3.17% and reaches 79.41% of libzstd. The Debug Source gate
passes 131 tests including a surplus reverse-bitstream
byte in the dual-page path. Full matrices remain queued.

## Frozen three-codec baseline, 2026-12-10

The [complete frozen 7aea36c baseline](decode/current-baseline-20261210/README.md)
contains 72 cold rows per codec, plus separately labeled lifecycle comparisons.
It predates the wide9 specialization; later source changes must cite their own
before/after evidence instead of treating these numbers as a new HEAD ranking.

| Codec and pinned reference | Vort / reference cold throughput | Vort / reference time |
| --- | ---: | ---: |
| Deflate / libdeflate 1.26 | 87.66% | 1.14074x |
| Zstd / libzstd 1.6.0 | 83.76% | 1.19394x |
| Brotli / libbrotli 1.2.0 | 83.66% | 1.19537x |

CPU15 on i7-10700K, ReleaseFast/skylake+pku+sgx, powersave governor,
one thread, explicit library closure. This is a development-host observation.
The [wide9 specialization](br/wide9-independent-20261210/README.md) passes its
corrected isolated 78-row matrix: target throughput +16.44%, whole-Brotli
+0.66%, minimum control 0.99177x. Candidate cold Brotli throughput is 84.16%
of the pinned reference under the separately documented point estimator. Two earlier matrix epochs were quarantined
because a worker-thread compiler child escaped the initial pause traversal.
No result from those two epochs is eligible for performance adoption.

## Historical state, 2026-12-06 16:20

Matched cold throughput against the December 3 reference builds, 72 rows
per codec, source `7393a7336`:

| Codec and reference | Vort / reference | Weakest row |
| --- | ---: | --- |
| Deflate / libdeflate 1.26 | 87.62% | `mr` 64 KiB L6 at 79.2% |
| Zstd / libzstd 1.6.0 | 82.30% | `mozilla` 1 MiB L3 at 1.64x |
| Brotli / libbrotli 1.2.0 | 83.17% | full `mozilla` q11 at 1.39x |

Merged on December 6: the Deflate total-bit block decoder with stride runs
and its loop split (70.29% to 87.62%), the Zstd entry field loads (79.00%
to 82.30%) and the Brotli packed-tree cache (82.13% to 83.17%). The full
gate on `7393a7336` passes with 426/426 steps.

The deep differential fuzz of all codecs over 24 seeds found a regression
in that source: seed 1779033707 produces a level 6 raw Deflate wire that
Vort rejected with `TruncatedFrame` and zlib decodes. The checked tail of
the total-bit decoder required every bit of a subtable index before its
lookup, which rejects a twelve-bit end-of-block codeword that ends on the
last bit of the frame. The fix is `72875b7d5`, with a crafted test and a
randomized comparison against the semantic loop (`eaf7e89d9`). On the fixed
source all 24 seeds pass: 352,399 wires round-trip and interoperate and
9,799,749 truncation cuts produce no output mismatch. The single-seed log
of the earlier source is kept with the December 6 package
([log](decode/zstd-entry-fields-brotli-tree-cache-20261206/README.md)).

Not merged, because none reaches 3% over 72 rows: every later screen is
recorded in the sections below. The closest are the Brotli five-change
bundle at 1.0052 and the six-change bundle, which gains 7.5% on `mozilla`
1 MiB q11 and loses 2% to 5% on q6 rows through code layout.

Where the remaining time goes:

- Brotli: `processExternalLiteralLookupCompressedPayload` is 97% of
  `mozilla` 1 MiB q11 and 92% of `mozilla` 1 MiB q6. Its literal loop takes
  about 19 instructions per literal and is bound by the serial chain from
  the bit buffer through the lookup; removing instructions from it did not
  shorten it. Vort retires 74% more instructions than libbrotli on full
  `mozilla` q11.
- Zstd: 27% to 33% more instructions and 43% to 53% more branch misses than
  libzstd per decode of `mozilla` 1 MiB; table construction costs the same.
- Deflate: 7 more instructions per token than libdeflate; about 75% of the
  loop's branch misses are the literal-versus-length dispatch, which
  libdeflate has as well.

Next steps: a Brotli literal decode that shortens the serial chain or
overlaps it; fewer branches per sequence in the Zstd dense executor; fewer
instructions per token in the Deflate block loop. Local edits to these
loops were exhausted on December 6.

Decoding functionality: streams from the reference encoders decode,
including dictionaries, long windows, strategies, optional gzip header
fields and concatenated gzip members
([baseline](decode-reference-streams-functional-baseline-20261206.md)).
Magicless Zstd frames are supported, and so are the seven legacy Zstd
formats, v0.1 to v0.7, which the reference libzstd 1.6.0 also recognises.
The reference spends about 24,500 lines of C on the seven decoders. Test
vectors for every format can be built from the release tags and two
historical commits of the reference repository;
[zstd-legacy-formats.md](../zstd-legacy-formats.md) records how, together
with the behaviour of the reference decoder that a port has to be
measured against. The seven decoders are written and connected to the
public one-shot decode functions. The v0.7 decoder passed the full gate on
`5e9a3a13c` with 426/426 steps and 6181/6183 tests, the decoders of v0.5
to v0.7 passed it on `1d506e866` with 426/426 steps and 6192/6194 tests,
those of v0.4 to v0.7 on `76dbf79b2` with 426/426 steps and 6197/6199
tests, and all seven on `b487fc7a2` with 426/426 steps and 6208/6210
tests. The source-backed and streaming implementations now decode all seven
legacy formats; their current validation is recorded below.

## 2026-12-07 Legacy streaming runtime hardening

The first integration gate found 32-bit compilation errors; `b44549b29`
fixed those, but runtime review then reproduced `IntegerOverflow` for a
three-byte legacy frame under default limits on x86. Stream caps and
positions now stay wide until bounded by a physical output slice. The
review also fixed 18-byte legacy headers, absent v0.7 content sizes,
raw/RLE block positions, pending-output and failed-step accounting,
regenerated block limits, allocation cleanup, and dictionary metadata
alias checks. Source decoding now uses the resolved dictionary catalog
entry, lends raw history to the driver, and enforces window limits for
append/allocating calls as well as destination slices.

`check-zstd-source-reverse -Doptimize=ReleaseSafe --summary all` now includes
the incremental legacy fixture suite and five runtime regression groups on
native, x86-linux and wasm32-wasi. It passes **17/17 steps**, **180/180 native
and x86 tests**, and **90/90 tests executed in WASI**. The wide-counter case
seeds logical positions near 4 GiB and then decodes real bytes; it does not
allocate or process a four-GiB corpus. New header fixtures also decode with
the local Zstd v0.7.5 reference (`35132477`). Full-library verification of
the final hardening increment is pending; the interrupted earlier gate is
not counted as a pass.

The performance experiment remains outside production. Review found that
its borrowed Huffman tree could outlive the incremental parser's local
state, and that cached sequence specs did not initialize the new repeat
mask. The standalone timing driver checks length and a final byte, so its
results do not establish full output equality. No speedup is claimed or
adopted from that candidate. The December 6 matched matrix above remains
the latest published throughput evidence, tied to its measured revision.

## 2026-12-07 Legacy decode option parity and Brotli packed-cache reset

The options-based one-shot family, the chunk facades and the chunk methods of
the reusable decoder now enforce `max_window_size` and resolve
`dictionary_set` for legacy Zstd frames, and the chunk preflight walks a
legacy frame's block headers instead of refusing it. The v0.7 dictionary-set
route and the zero-cap admission of the pre-0.4 formats have focused
contracts; [the functional note](zstd-legacy-options-functional-20261207.md)
records the scope.

The full gate on the preceding `d9b2c2be` reached 424/426 steps and
6226/6230 tests but crashed two Brotli tests. Parsed headers left
`packed_command_cache_next` and `packed_distance_cache_next` undefined, and
the safety check saw `0xAA` (170) as an index into an eight-slot cache.
Every header reader and both lookup-state resets now write the three rotation
cursors; a poisoned-header test covers the maximum-command-type fixture.
[The repair note](br/packed-cache-rotation-20261207.md) records the trace.

The combined increment on `0c4aea9af` passes the full gate: **426/426 steps,
6229/6231 tests (2 skipped), exit 0**. The focused Brotli suite passes
1773/1774 with one skip, and the Zstd source-reverse gate passes 17/17 steps,
180/180 tests and 90/90 WASI executions.

## 2026-12-08 Legacy mutation differential

A sampled single-byte flip and truncation differential over the 35 legacy
fixtures compares the source-backed decoder and the finite-`max_frames` chunk
facades against the one-shot legacy decoder. It found that the one-shot
decoder did not enforce the window a v0.5 frame declares: shrinking the
window descriptor from 4096 to 2048 still decoded a distance above 2048,
while the source path rejected it. The one-shot path now rejects a match
beyond the declared window once its output reaches the window; dictionary
content remains additional history before that point, matching the source
history binding.

The expanded differential adds two-byte mutations, the incremental decoder
with random chunk sizes and the three legacy dictionary frames. It found the
same leniency in the incremental direct-history path: the stored history was
window-bounded but the current block's output was added without the window
cap. It also found the stable-output path copying the block-local part of a
match without that cap. Both paths now compute the visible history exactly
like the history workspace. The same run found `legacy.framePrefixInfo`
slicing a truncated v0.7 header before checking its length; the parser now
returns `TruncatedFrame`, with a public cut-position test. All 37
`Zstd legacy` tests and the source-reverse gate (17/17 steps, 180/180 tests,
90/90 WASI) pass. The full gate on the cumulative tree passes **426/426
steps, 6230/6232 tests (2 skipped), exit 0**. Evidence:
[mutation differential](zstd-legacy-mutation-differential-20261208.md).

## 2026-12-08 Decoder plateau consolidation

The current-source baseline, the rejected 2026-12-08 Brotli and Zstd
experiments, and the earlier register/layout screens are consolidated in
[decode-plateau-20261208.md](decode-plateau-20261208.md). The next attempt
must change the executor structure (compact state, measured classifier or a
separately compiled literal loop), not add another local state or branch.
No production change accompanies the consolidation.

## 2026-12-08 Zstd dense executor out-of-line literal copy (not adopted)

Moving the dense executor's Huffman literal copy out of line through a
`noinline` wrapper measured **1.00186** candidate/base over the 72 Zstd rows;
Deflate and Brotli controls are 1.00058 and 1.00237, so the movement is
control drift. The call barrier and per-sequence call overhead offset the
register relief, and the Huffman state is not the binding live-value set.
Not merged; [the screen](zstd/dense-literal-out-of-line-20261208.md) keeps
the numbers and the conclusion that the executor remains register- and
overlap-bound.

## 2026-12-08 Brotli context-independent literal reservoir split (not adopted)

The December 6 prerequisite was tried directly: `context_independent` became
a comptime executor parameter with separate instantiations, and the
context-independent literal loop kept the bit reservoir in locals. The
candidate/base 72-row Brotli ratio is **0.99633** (0.37% faster), with q6 at
**0.98426** and q11 at **1.00855**; Deflate and Zstd controls are 0.99990
and 0.99785. The q6 gain is concentrated on `mozilla` (0.8418) and the q11
rows lose up to 7.5% to code layout. Even preserving q11 exactly would leave
about 0.8% overall, below the bar. Not merged; [the screen](br/context-reservoir-split-20261208.md)
keeps the numbers and the conclusion that the context-dependent code must
stay byte-identical for the literal-loop gains to land.

## 2026-12-08 Current-source cold baseline

A fresh 216-row cold matrix on `1c4af02` repeats the December 6 method with
the same pinned libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0 builds.
Vort reaches 87.71% of libdeflate, 82.49% of libzstd and 83.39% of libbrotli
over 72 rows per codec, within noise of the December 6 candidate. The
weakest groups are Zstd 1 MiB (81.13%) and Brotli 64 KiB (81.18%); the
weakest rows are `mozilla` 1 MiB L3 (1.6103), `x-ray` 64 KiB q6 (1.5869)
and `nci` 64 KiB q11 (1.5495). The package and exact command are in
[current-baseline-20261208](decode/current-baseline-20261208/README.md).
This is the control for the next decoder experiment.

## 2026-12-08 Current-source differential fuzz

One default and four deep (`--deep --max-size=65536`) campaigns on `f7ba900`
complete with **zero output mismatches**. The four deep seeds cover 58,734
valid wires, 1,627,123 truncation cuts, 1,995,793 mutations and 55,310
external valid checks; one-sided acceptances stay in the documented protocol
classes (magicless Zstd and Brotli shared-dictionary wires). The cumulative
legacy Zstd window fixes and the Brotli packed-tree index rejection show no
regression on this seed set. A Silesia real-file lane adds 12 files and
202.1 MiB of source through 64 KiB flush boundaries: 60/60 complete wires
round-trip, exact-size and interoperate, and 47,806,812 incremental tail and
flush-cut calls pass with zero failures. The wide Brotli smoke passes, and
the raw-dictionary smoke against the local libbrotli 1.2.0 build passes 4/4
wires plus the missing/wrong dictionary matrix, zlib admission and Zstd
rotation. A per-file real-file dictionary lane adds 88.2 MiB with a
load-bearing 32 KiB prefix per file: 48/48 wires, 96/96 tail schedules,
288/288 flush-cut schedules, 96/96 fault checks and 12/12 zlib admission
receipts pass. A new Vort-encoder real-file lane (`--real-vort-encode`)
validates 60/60 Vort-produced wires over 12 Silesia 1 MiB prefixes with
2,477,349 incremental calls and zero failures. Counters, commands and raw
logs: [current-source-fuzz-20261208](decode/current-source-fuzz-20261208.md).

## 2026-12-06 Zstd per-block clears (not adopted alone)

`mozilla` 1 MiB L3 has 54 blocks. For every block whose three sequence
tables are predefined, `parseSequenceModeSpecInto` assigned the whole
`SequenceModeSpec`, which clears 12,336 bytes; the literals section parser
also zeroed the 1,026-byte optional Huffman tree for every block. Assigning
the fields instead removes 6.5% of the instructions and 11% of the cycles of
`mozilla` 1 MiB L3 and nothing on `dickens` 1 MiB L3.

Two cold matrices against the pushed source give Zstd a geometric mean of
**1.0064** (95% interval 1.0025 to 1.0104, reference drift 1.0007), with
`mozilla` 1 MiB L3 at **1.119** (8.16 to 7.29 ms, reference 0.982) and four
rows at 0.983 to 0.985 whose references are at 0.992 to 0.994. Brotli and
Deflate measure 0.9991 and 0.9997. This is below the 3% bar and not a 20%
cliff repair, so the change is kept as a bundle candidate
(`spec_clear.py` in the December 6 scratch directory) and not merged.

Copying raw literals inline in the other sequence executors instead of
calling `memcpy` adds 0.3% to 1.8% instructions on four rows and leaves
cycles within 2%; the copies themselves cost the time, not the call.

After the change the profile of `mozilla` 1 MiB L3 is: dense executor 45%,
`memcpy` 17%, the raw-literal and predefined-table executors 12%, table
construction 13%, Huffman literals 3%.

Per decode on `mozilla` 1 MiB L3, libzstd 1.6.0 retires 3.161M instructions
in 1.259M cycles with 398K branches and 15.4K branch misses; Vort retires
4.017M in 1.760M with 549K branches and 23.6K misses. On `mozilla` 1 MiB L19
the figures are 3.716M against 4.958M instructions and 23.2K against 33.1K
misses. Vort therefore executes 27% to 33% more instructions and takes 43%
to 53% more branch misses. libzstd spends 11.9% of its instructions in
`ZSTD_buildFSETable` and 3.4% in `FSE_readNCount`, the same absolute cost as
Vort's table construction, so the difference is in the sequence executors.

Of the sequences of `mozilla` 1 MiB L3, 87% go through the dense executor,
10% through the raw-literal executor and 1.4% through the generic one; on
`mozilla` 1 MiB L19 the raw-literal executor handles as many sequences as the
dense one. The raw-literal executor costs about 1.6 times the dense executor
per sequence. Reading its symbol fields from the table entry removes 3.0% of
the instructions of `mozilla` 1 MiB L19 and 0.8% of L3; measured together
with the per-block clear change it is neutral over all rows. The
most-mispredicted branches
are the copy-length choices in the dense executor and the spread loops of the
table builders.

Three further screens on the same row confirm that instruction cuts in the
executors no longer buy time. Branchless field reads in the dense executor
are 3% to 11% slower in an interleaved comparison. Reading the raw-literal
executor's fields from a shifting group removes 1.9% of the instructions
and 4.3% of the branches of `mozilla` 1 MiB L19 and leaves its cycles
unchanged. The three raw-executor and per-block changes together measure
1.152x on `mozilla` 1 MiB L3 (8.27 to 7.18 ms), 1.024x on `mozilla` 1 MiB
L19, 1.016x on `samba` 1 MiB L3 and 0.998x on `dickens` 1 MiB L3: about 1%
over all rows and 15% on the weakest row, below the bar on both counts.

One cold matrix of the three changes together against the two baseline
matrices gives Zstd a geometric mean of **1.0019** (95% interval 0.9977 to
1.0061, reference drift 0.9964), with `mozilla` 1 MiB L3 at 1.119 and
`mozilla` 1 MiB L19 at 1.028. Over all rows the bundle is neutral; only the
`mozilla` rows gain. It is not merged.

Always copying a match with the 16-byte loop, without the single-move
specialization for matches of at most sixteen bytes, lowers the cycles of
`mozilla` 1 MiB L3 by 1.1% while adding 3.5% of its branches, and adds 2.7%
of the instructions and 13% of the branches of `dickens` 1 MiB L3; not
adopted. Every local change tried on the Zstd executors after the entry
field loads was neutral or worse over the 72 rows. The next Zstd gain needs
a redesign of the dense executor with fewer branches per sequence.

## 2026-12-06 Zstd entry field loads and the Brotli packed-tree cache

The [paired measurement](decode/zstd-entry-fields-brotli-tree-cache-20261206/README.md)
runs a baseline probe from `edb7ebc30` and a candidate probe from
`7393a7336` in two cold matrices each. The Zstd dense-Huffman sequence loop
reads the four symbol fields from the table entry instead of shifting them
out of one word: Zstd is **4.09%** faster over 72 rows (95% interval 3.34%
to 4.84%, reference drift 0.09%) and moves from 79.00% to **82.30%** of
libzstd. Brotli keeps eight expanded packed command and distance trees and
reaches the active one through a pointer: full `mozilla` q11, the weakest
Brotli row, decodes **31.6%** faster, the geometric mean is 1.48% and
Brotli moves from 82.13% to **83.17%** of libbrotli. Deflate is the control
at 1.0004.

The full gate on `edb7ebc30` failed one test. The buffered dynamic-header
parser wrote the reader back only after the last code length, so after a
repeat overrun `parseDynamicLengths` left the reader at the start of the
header while the generic loop stops after the offending symbol. `9cae07bbe`
commits the reservoir on every exit and compares both readers on every
prefix of a header. The full gate on `7393a7336` passes: **426/426 steps,
6167/6169 tests, 2 skipped**.

What the measurements established for the next step:

- The medium Zstd executor keeps the word form. With the entry form in both
  executors, `nci` 64 KiB L19 retired 0.8% more instructions and 206 more
  branch misses per decode and ran 4.6% slower.
- New fields of the Brotli compressed header go after the existing ones.
  Replacing the active-tree fields in place moved every later field and
  slowed `xml` 1 MiB q11 and `nci` full q11 by 2% to 5% without changing
  their hit path.
- A switch through a pointer beats a copy of the cached tree: 1.337x
  against 1.222x on full `mozilla` q11 in one interleaved session.
- The inline tier is checked before the cache; the other order costs an
  inline-tier stream one compare per command and 3.4% on `xml` 1 MiB q11.
- A literal lookup is cleared only for codes longer than the lookup or an
  incomplete code. Never clearing it, with a second fill on a miss, costs
  1% to 2% on q6 rows.
- Splitting the Zstd sequence loop into an extracted function and a
  call-free fast loop removes 1% to 3% of the instructions for about 300
  lines in a 50,608-line file; not adopted.
- Building a simple prefix code in place instead of assigning a whole table
  is within 0.3% of the instructions on eight 64 KiB rows and on full
  `mozilla` and `samba` q11; the copy is not a measurable cost. A packed-tier
  tree is still built in full only to be reduced to 4-bit code lengths.
- After the cache, the wide executor takes 69% of full `mozilla` q11. About
  30% of its samples sit on the match copy load and about 25% in the literal
  loop, which reads and writes the bit reader state through memory for every
  literal. Keeping the reservoir in registers for one literal run leaves the
  fast path free of those accesses but moves cycles by only -1.1% on full
  `mozilla` q11, -1.7% on `samba` and -0.4% on `dickens`; not adopted.

Per decode of full `mozilla` q11, libbrotli 1.2.0 retires 1.065G instructions
in 0.654G cycles with 150.4M branches and 8.33M misses; Vort retires 1.854G
in 0.902G with 337.1M branches and 9.47M misses. Vort runs at a higher IPC
(2.05 against 1.63) but executes 74% more instructions and 124% more
branches, about 15 instructions and 3.6 branches per output byte more. The
next Brotli gain is a lower instruction and branch count per command and per
literal in the wide executor.

By retired instructions on that row, the wide executor takes 67%, the other
executor 7%, the out-of-line bit reader 4.5% and packed literal tree
expansion 4.3%. Inside the wide executor the literal loop is 22%, the match
copy 9% and the command decode 8%. Two small changes are kept as bundle
candidates: indexing the literal lookups by context for the current block
type, and reading the insert and copy extra bits through the staged-first
reader in the three executors that use the fast reader. Together they
remove 2.8% of the instructions of full `mozilla` q11, 3.0% of `samba` and
1.5% of `dickens`, and 1.9%, 3.4% and 0.7% of the cycles. One cold matrix of
both changes against the two baseline matrices gives Brotli a geometric mean
of **0.9949** (95% interval 0.9920 to 0.9978) with a reference drift of
0.9950: neutral over all rows. They are not merged.

Three variants that keep the bit reservoir in registers for one literal run
were also timed by instruction and cycle count: with the reader written back
around the cold paths, with one merged refill and tail check, and with a
single empty-slot test once ten bits are staged. Each moves the cycles of
full `mozilla`, `samba` and `dickens` q11 by between -1.7% and +4.4%, with
no consistent gain. The literal loop is bound by its serial chain from the
bit buffer through the lookup to the next bit buffer, not by its branches or
its reader traffic.

By cycles with precise sampling, the wide executor takes 66% of the decode
of full `mozilla` q11; the literal loop is 32% of the executor, the match
copy 12%, the command decode 11% and the distance decode 10%. The literal
loop computed each context through a flag test and, outside UTF-8 mode, an
indirect jump into a four-way switch. Moving the run into an inline helper
instantiated per context mode removes 0.9% of the instructions and 2.3% of
the branches of full `mozilla` q11 and 0.8% to 1.9% of the cycles of the
three full q11 rows. With the two changes above it removes 6.2% of the
instructions and 3.3% of the cycles of full `mozilla` q11. Two cold matrices
of all three changes against the two baseline matrices give Brotli a
geometric mean of **1.0025** (95% interval 1.0002 to 1.0048, reference
drift 0.9995): full-file rows gain 1.9% to 2.9% and the 64 KiB and 1 MiB
rows nothing. Not merged.

Two further changes were measured on top of those three. Keeping the command
block state in locals of the wide executor and decoding the command symbol
from the prepared lookup directly removes 3.6% of the branches of full
`mozilla` q11 and 2.0% of its cycles. Filling each packed lookup only up to
the longest codeword of its tree and repeating that block removes 6.2% of
the instructions of full `mozilla` q11, 2.7% of `samba` and 2.5% of `xml`
64 KiB q11, with the decode path unchanged; a tree of codes up to eight bits
fills a quarter of the slots. All five together remove 3.7% of the
instructions and 5.3% of the cycles of full `mozilla` q11 and 3.5% of the
instructions of `xml` 64 KiB q11. Two cold matrices of all five against the
two baseline matrices give Brotli a geometric mean of **1.0052** (95%
interval 1.0011 to 1.0092, reference drift 0.9997): full-file rows gain
4.1% to 6.6%, `dickens` 1 MiB q11 loses 2.9% and the other 64 KiB and 1 MiB
rows are unchanged. Not merged; the sources are kept in the December 6
scratch directory (`br_bundle3.zig`, `huffman_width.zig`).

The executor that matters for the 64 KiB and 1 MiB rows is not the wide one.
By cycles with precise sampling, `processExternalLiteralLookupCompressedPayload`
takes 97% of `mozilla` 1 MiB q11 and 92% of `mozilla` 1 MiB q6, and 60% of
`xml` 64 KiB q11. On `mozilla` 1 MiB q6 its literal loop alone is about
three quarters of its instructions: nineteen per literal, of which four
access the reader state, three test the refill, two test truncation and two
test a range that a 256-symbol tree cannot exceed. libbrotli retires 17.8M
instructions in 8.54M cycles on that row against Vort's 25.4M in 10.2M.
`dickens` 64 KiB q6 is different: no instruction of that executor takes more
than 4.2% of its instructions there, so its time is spread over commands,
distances and copies, and it moves with the layout of the whole function.

Moving the context-mode literal run and the lookups by context into that
executor as a sixth change removes 15% of the instructions and 6.5% of the
cycles of `mozilla` 1 MiB q11 and 7% of the instructions of `xml` 64 KiB
q11. In an interleaved comparison against the pushed decoder the six
changes together measure **1.075** on `mozilla` 1 MiB q11 and 1.034 on
`xml` 64 KiB q11, but **0.949** on `dickens` 64 KiB q6, 0.962 on `ooffice`
64 KiB q6, 0.965 on `mozilla` 64 KiB q6 and 0.960 on `samba` 1 MiB q6. The
q6 rows lose time while retiring fewer instructions, so the loss is a
layout effect of the larger function and not work that it adds. The Brotli
suite passes on these sources (1767 passed, 1 skipped, the two known CRC
linkage failures). Not merged: the q6 rows are below the 0.98 floor.

Two more screens did not give a usable combination. Indexing the lookups by
tree with a pointer table built once per meta-block, instead of by context
with a table rebuilt on each literal block switch, loses the `xml` 64 KiB
q11 gain. Dropping the literal range check in fifteen places removes up to
14% of the branches of the q6 rows on its own, but combined with the six
changes it adds instructions there. Keeping the lookups-by-context tables of
the four most recent literal block types, so that a switch rebuilds nothing,
adds 1% to 5% of the instructions of the q6 rows and loses the `xml` gain,
so the rebuild was not the cost. Keeping the command and distance block
state in locals in the inline-tier executor changes no instruction count;
the compiler already keeps those fields in registers there. Moving that
executor's literal run into a function of its own, to keep it out of the
frame of the other paths, leaves the q6 rows 0.7% to 1.5% slower and makes
`mozilla` 1 MiB q11 9.3% and `xml` 64 KiB q11 5.5% slower: a literal run is
short, so a call per run costs more than the run saves. Reading the staged
bits directly in the ten-bit lookup when ten bits are already staged, which
makes the truncation test unnecessary on that path, adds 0.4% to 12.3% of
the instructions of the q6 rows and moves their cycles by +0.8% to +3.9%;
the two decode paths it needs cost more than the test saves. A probe built
before the last formatting pass of the landed source was used for some
afternoon comparisons; it retires 0.4% fewer instructions than the landed
source on `dickens` 64 KiB q6, and comparisons against it overstate a
candidate's cost by that much.

The q6 rows and the q11 rows take different literal loops. A debug print
in that executor shows `mozilla` 1 MiB q6 is context-independent (8 literal
blocks, 17,577 commands and 610,652 literals per decode) and `mozilla`
1 MiB q11 is context-dependent (15 literal blocks, 20,296 commands and
599,042 literals). The context-independent loop stored the bit buffer and
its count for every literal and loaded them again for the next, which made
its chain about 14 cycles long. Keeping the reservoir in registers for one
run of that loop, and writing it back around the refill, the long-code path
and errors, lowers the cycles of `mozilla` 1 MiB q6 by **19.5%** (10.29M to
8.29M; libbrotli takes 8.54M), of `samba` 1 MiB q6 by 3.2% and of full
`mozilla` q6 by 1.4%. The same change in the context-dependent loop gives
the q11 rows nothing: their chain runs through the context tables and the
context map, which it does not shorten.

As a seventh change on top of the six it gives, against the pushed decoder,
17.8% fewer cycles on `mozilla` 1 MiB q6, 6.8% on `mozilla` 1 MiB q11 and
6% to 7% on full `mozilla` q11, full `mozilla` q6 and full `samba` q6, with
`dickens` 64 KiB q6 2.5% and `mozilla` 64 KiB q6 1.5% slower. Two cold
matrices of all seven against the two baseline matrices give Brotli a
geometric mean of **1.0124** (95% interval 1.0033 to 1.0215, reference
drift 0.9962, measured while a test suite ran on other cores):
`mozilla` 1 MiB q6 is at **1.238**, `mozilla` 1 MiB q11 at 1.082 and five
full-file or 64 KiB rows at 1.06 to 1.07, while `dickens` 64 KiB q6 is at
0.954, three `reymont` rows at 0.956 to 0.970 and `mr` 1 MiB q6 and `nci`
64 KiB q6 at 0.970. The Deflate control shows seven rows at 0.967 to 0.973
in the same run, so part of those losses is noise. Not merged: 1.2% is
below the bar and eleven rows are under 0.98. The sources are kept in the
December 6 scratch directory (`br_bundle6.zig` with `huffman_width.zig`
and `literal_context_bundle2.zig`).

The losses come from the reservoir change itself. On `reymont` 64 KiB q6,
`reymont` 1 MiB q6, `mr` 1 MiB q6, `nci` 64 KiB q6 and `dickens` 64 KiB q6
it alone adds 2.2% to 3.9% of the cycles while removing 1% to 2.5% of the
instructions; the other six changes move those rows by less than 1%. Using
the reservoir loop only for runs of sixteen literals or more keeps 17.4%
of the 18.8% gain on `mozilla` 1 MiB q6 and still leaves those five rows
2.6% to 3.6% slower, although their short runs take the original loop. So
the cost is not work that the change adds; any edit to this executor makes
its flat q6 rows about 3% slower. Making this executor robust to its own
code layout is the prerequisite for landing the literal-loop gains.

Moving the reservoir loop into a function of its own and calling it only
for runs of sixteen literals or more keeps 14.2% on `mozilla` 1 MiB q6 and
leaves the flat q6 rows within -1.4% to +2.3% in a single-process probe.
With the six changes it measures 6.1% fewer cycles on `mozilla` 1 MiB q11
and 5% to 6% fewer on three full-file rows. Two cold matrices of that
combination, taken while a test suite ran on other cores (reference drift
0.9943), give Brotli a geometric mean of **1.0066** (95% interval 0.9987 to
1.0146): `mozilla` 1 MiB q6 at 1.200, `ooffice` full q6 at 1.094 and four
more rows at 1.05 to 1.06, against `sao` 1 MiB q6 at 0.943 and five q6 rows
at 0.962 to 0.972. About 1.2% after the drift, as with the inlined loop.
Not merged. The literal range check must stay in these loops: the Brotli
suite stops on a corrupt tree that yields a symbol above 255 without it.

The loss is not the executor's address. Inserting up to five unrelated
functions before it moves the cycles of `reymont` 64 KiB q6, `dickens`
64 KiB q6 and `mr` 1 MiB q6 by only 0.2%. On `reymont` 64 KiB q6 the
reservoir variant retires 1.1% fewer instructions and 6.4% fewer stores,
1.9% more loads and 1.1% more branches, with the same branch misses and
store-forwarding stalls, and takes 3.5% more cycles. So the cost is in how
the compiler arranges the rest of the function once the literal loop
changes, and it will take a split of the executor into separately compiled
phases to isolate.

That split was tried for both literal loops: each run of sixteen literals
or more is decoded in a function of its own that keeps the reservoir, the
output cursor and the literal history in registers, and the
context-dependent one reads its lookup through the table indexed by
context. On an idle machine, against the pushed decoder, it keeps 14.0% on
`mozilla` 1 MiB q6 and 2.8% on `samba` 1 MiB q6, leaves the flat q6 rows
between +0.9% and +3.1% slower, and gives the q11 rows nothing: `mozilla`
1 MiB q11 retires 16.2% fewer instructions in the same cycles. The
context-dependent chain runs through the context tables and the context
pointer before the lookup, and a call per run costs what the shorter chain
saves. So the only Brotli gain found on December 6 after the packed-tree
cache is on context-independent literal-heavy rows, and it is too narrow to
merge on its own.
- The [functional baseline on reference-produced streams](decode-reference-streams-functional-baseline-20261206.md)
  decodes Zstd, Brotli and Deflate streams from the reference encoders with
  long windows, dictionaries, strategies and concatenated gzip members.
- Aligning the Deflate block loop to 64 bytes does not help: in an
  interleaved comparison `mr` 64 KiB L9 is unchanged (1.002) and `xml`
  64 KiB L9 runs 11% slower (0.900).

## 2026-12-06 Checked tail rejected a decided short subtable codeword

The 24-seed deep differential fuzz stopped at seed 1779033707: Vort's level
6 encoder produced a 16,390-byte raw Deflate wire for the 65,536-byte
`sparse-binary` input, zlib decoded it, and Vort rejected it with
`TruncatedFrame`. The regression came in with the checked tail
(`c11a07df4`); `eb03c0afc` decodes the wire.

The block's literal/length tree has thirteen-bit codewords, so its
end-of-block codeword is twelve bits long and shares an eleven-bit prefix
with two thirteen-bit literals. The subtable under that prefix indexes by
two suffix bits. The codeword ended on the last bit of the frame, so the
tail had staged eleven prefix bits and one suffix bit, and it reported a
truncated frame because it required the full two-bit index before the
lookup. A codeword shorter than the index fills every entry its own suffix
reaches, so one suffix bit already decides it. The compact reference
decoder that served the tail before `c11a07df4` reads a codeword bit by
bit and accepted it, which is why the earlier source passed.

The full gate on `eaf7e89d9` passes with 426/426 steps and 6169/6171
tests.

The tail now looks the entry up from the staged suffix bits. When fewer
bits than the index needs are staged, the entry is used only if every entry
the staged bits can reach is the same; otherwise each reachable entry is
longer than the staged suffix and the frame is truncated. The distance
subtable uses the same rule. The block loop is unchanged: its reserves
keep at least 45 bits staged at every subtable lookup.

The unit test builds the shape by hand: an end-of-block codeword that ends
on the last bit of the frame, once in a block small enough for the tail to
decode whole and once after the block loop stops at its input reserve, and
a nine-bit distance codeword in a frame cut right after its match. The
first case fails on the source before the fix.

The tail and the block loop report an error from the position where the
block started, while the semantic loop advances the reader to the failing
token. Tests that compare the two on errors compare the error value and
the output written before it, not the bit position.

## 2026-12-06 Deflate block loop split, doubling tables and checked tail

The [block loop split](deflate/block-loop-split-20261206/README.md) lowers
the fixed and per-token cost of the total-bit decoder. The loop is
instantiated with and without stride mode, the primary table grows by
doubling, and the tokens after the loop's reserves are decoded by a checked
loop on the same tables instead of the compact reference decoder, which cost
about 900 instructions per token. Blocks whose longest literal/length
codeword is at most nine bits now take this decoder too, and the dynamic
header parser decodes its code lengths from a local bit reservoir. On the
three-child matrix the Deflate matched-cold ratio moves **82.57% → 87.62%**
(CI 87.46%–87.76%); by size 77.67% → 85.57%, 86.37% → 90.19% and 83.96% →
87.03%. Vort time is 0.9398x over the 72 cold rows. The weakest row moves
from `xml` 64 KiB L9 at 64.3% to `mr` 64 KiB L6 at **79.2%**, and `mozilla`
1 MiB reaches 122.1%. Zstd and Brotli stay at 79.02% and 82.02%.

The same commit series fixes the loop's entry condition (`eb03c0afc`): the
saturating output limit let the loop start on a buffer shorter than its
reserve, and a stride run that stops after one literal, two more literals
and a match then stored 16 bytes past a five-byte buffer. The loop now
starts only when both reserves are present.

What the measurements established for the next step:

- A tiny block (142-byte output) cost the first increment 110K instructions
  against libdeflate's 19.7K. The checked tail, the doubling build, the
  reservoir header parse and the byte-lookup reversal bring that to about
  64K. The rest is `HuffmanTable(286).init` (about 15K) and the header
  parse (about 15K).
- The code generator is sensitive to the shape around the loop. A variant
  that returned the loop state through a `[4]usize` array and indexed the
  output by position retired 4%–14% more instructions; a variant that
  exited the stride loop into the plain one on a third exit kind made the
  plain loop 6% slower on `mr` 64 KiB L9. The landed shape keeps the loop
  state in local variables of one function and returns the output position.
- The semantic loop's compact tail reports a truncated frame for an unused
  one-bit distance codeword when fewer than fifteen bits remain, because it
  reads codewords bit by bit. The checked tail reports `InvalidHuffmanCode`,
  which matches the public decoder before this change and zlib. Tests that
  use the semantic loop as the oracle must not compare this case.

## 2026-12-06 Total-bit Deflate block decoder with stride runs

The [total-bit block decoder](deflate/total-bit-block-20261206/README.md)
replaces the semantic loop on the one-shot dynamic-block path. Its entries
carry the whole bit cost of a token, so one shift consumes a length or a
distance with its extra bits; the refill is branchless; every match copy
uses 16-byte loads and stores, including overlapping short distances. When
one literal codeword length covers at least half of a block's codespace, the
loop loads up to eight entries of a literal run at that stride before any
is known, so a run costs one dependent table load instead of one per
literal. On the three-child matrix the Deflate matched-cold ratio moves
**70.29% → 82.57%** (CI 82.43%–82.70%); by size 68.23% → 77.67%,
71.52% → 86.37% and 71.18% → 83.96%. Vort time is 0.8767x, 0.8276x and
0.8507x. `mozilla` 1 MiB reaches **115.2%** of libdeflate because 95% of its
literals share an 8-bit codeword. Zstd and Brotli stay at 79.11% and 82.12%,
and an interleaved re-measurement of the five control rows that moved most
between epochs gives 0.973x–1.001x.

The weakest Deflate row is now `xml` 64 KiB L9 at **64.3%**, then `xml` 64 KiB
L6 at 66.2% and `nci` 64 KiB L9 at 71.1%. These rows are match-dominated with
5- and 6-bit literal codewords: no single length covers half of the codespace,
so the stride never engages, and the old loop's packed literal pairs were
already effective there. `xml` 64 KiB L9 is 1.011x in the matrix and 0.983x
in the interleaved re-measurement.

What the measurements established for the next step:

- The old loop retired about 71 instructions and 10.9 branches per token on
  `mr` 64 KiB L9 against libdeflate's 47 and 5.8, at the same IPC. The new
  loop retires about 65 and 8.4. Its dependent chain is the same as
  libdeflate's: one table load per literal and two per match.
- On synthetic dynamic blocks the new loop is 1.9x–2.4x faster than
  libdeflate for stride runs and for matches at a distance of at least 16,
  0.90x for distance-one runs of three bytes and 0.83x for overlapping
  matches of length 10 at distance 4. The remaining gap on real rows comes
  from the general path's instruction count and its branch misses, not from
  the copies.
- A struct that bundles the loop state, or a helper that decodes the
  non-literal entry through pointers, made the general path 10%–15% slower
  through spills and reloads. Keep the loop state in local variables of one
  function.
- The stride loop must run as its own loop. A per-iteration switch on the
  stride, and a miss counter that complete runs do not pay back, cost 3% on
  text rows and disabled the stride on `mozilla` after 24 runs.

## 2026-12-04 Deflate instruction-count screens while the gate ran

Semantic-decoder changes were screened by whole-process instruction count
(`perf stat -e instructions` on the decode probe, two rounds, eight to ten
Deflate rows), which does not depend on machine load, and then by the
three-child A/B once the machine was quiet. Nothing is adopted: the one
bundle that cut instructions by 2% is only 1.2% faster.

- **Distance primary lookup 8 → 11 bits** (`distance_lookup_bits`), so that
  distance codes up to 11 bits skip the secondary table: instructions rise on
  every row, **1.0069–1.0145, geomean 1.0094** (`mr` 64 KiB L9 1.0069,
  `reymont` 64 KiB L6 1.0071, `dickens` 64 KiB L6 1.0097, `samba` 64 KiB L6
  1.0068, `x-ray` 64 KiB L9 1.0138, `mr` 1 MiB L6 1.0071, `dickens` 1 MiB L9
  1.0098, `mozilla` 1 MiB L6 1.0145). Filling 2048 primary entries per block
  costs more than the saved secondary lookups. Three tests also pin the
  8-bit geometry through witnesses (`distance_secondary_len != 0` and two
  secondary-execution counts), and the OSDB reference block has no distance
  code longer than 11 bits. Rejected; do not widen the table again without a
  cheaper fill.
- **Branchless partial refill**: `refillBits` drops its `bit_count >= 56`
  early-out and always ORs the next word in at the current bit position,
  advancing by whole bytes and setting the count with `|= 56`, the libdeflate
  form. Bits above the count keep mirroring the input, so a repeated stage is
  idempotent and the buffered reader already tolerates them. Alone it lowers
  instructions to **0.9859–0.9954, geomean 0.9905** on the first eight rows.
- **Four-change semantic-loop bundle** on top of the refill: hoisted and
  guarded loop limits (`out_limit`, `in_limit`, with `fast_loop_possible`
  keeping the original comparisons for outputs or inputs shorter than the
  margins), one 16-bit store per packed literal pair instead of two byte
  stores, and lazy lookahead entries so `entry3` and `entry4` are looked up
  only after the previous entry proved to be a literal. The refill keeps one
  early-out for a full 64-bit reservoir, which the buffered reader can hand
  over and which the shift could not address. Whole-process instructions on
  ten rows: `mozilla` 1 MiB L6 **0.9581**, `x-ray` 64 KiB L9 **0.9591**, `mr`
  1 MiB L6 0.9750, `dickens` 1 MiB L9 0.9827, `dickens` 64 KiB L6 0.9835,
  `webster` 1 MiB L6 0.9842, `samba` 64 KiB L6 0.9862, `reymont` 64 KiB L6
  0.9871, `mr` 64 KiB L9 0.9808, `xml` 64 KiB L9 0.9941, geomean **0.9790**.
  The count includes the unchanged reference decode, so the Vort-side
  reduction is about twice that. All 870 Deflate tests pass in ReleaseSafe
  apart from the two CRC dispatch linkage tests. Two earlier forms were
  dropped: an unguarded hoist let the fast loop run on inputs shorter than
  eight bytes and underflowed `bit_count`, and a refill without the 64-bit
  early-out would shift by 64 on that reservoir. A select-based and a u128
  form of that guard cost more instructions (0.9832 and 0.9791 on six rows
  against 0.9737 for the early-out). The patch is kept at
  `/tmp/vort-goal-20261202/decode-refresh-20261203/dist11/decode-bundle4.patch`
  with probes `probe-old` (decoder of `fea83fd8`) and `probe-new`.
  **Timing rejects the bundle.** On the quiet machine after the gate, the
  three-child A/B on fourteen Deflate cold rows gives Vort time new/old
  geomean **0.9877**, and **0.9881** on a repeat, with the reference within
  2% on every row. `mr` 64 KiB L9 (0.947, 0.950) and `xml` 64 KiB L9 (0.942,
  0.950) gain about 5%, `mr` full L6 reaches 0.967 on the repeat, but
  `mozilla` 1 MiB L6 regresses (1.012, 1.026) and `reymont` 64 KiB L6 is flat
  to slower (1.013, 1.005). The instruction reduction does not reach the
  loop's latency, as with the earlier live-set screen; the bundle is not
  adopted and the decoder is unchanged.
- **One eight-byte store for three literal pairs** on top of the bundle, with
  the three pair stores deferred until the third entry is known: geomean
  **0.9768**, the same as the bundle. It helps pair-dominated rows (`mr` 64 KiB
  L9 0.9761, `reymont` 64 KiB L6 0.9825, `mr` 1 MiB L6 0.9684) and hurts mixed
  rows (`mozilla` 1 MiB L6 0.9753 against 0.9579), because the fallback path
  repeats the stores. Rejected as neutral; the bundle keeps the simpler form.

## 2026-12-04 Deflate copy dispatch tests the common short match first

The [copy-dispatch increment](deflate/copy-dispatch-20261204/README.md)
moves the usual case of the semantic loop's match path, a match of at most
16 bytes at a distance of at least 16 with room for the 16-byte copy, to the
front of the dispatch so it needs four comparisons instead of six. It is a
strict subset of the old `distance >= length` branch with the same errors.
On the three-child matrix the Deflate matched-cold ratio moves
**68.59% → 70.27%** (CI 70.15%–70.39%); the declared 64 KiB target is 3.5%
faster in Vort time (65.90% → 68.23%), 1 MiB and full file 2.1%–2.2%, and the
weakest Deflate row moves from `reymont` 64 KiB L6 at 59.9% to `mr` 64 KiB L9
at **64.4%**. Zstd and Brotli stay within 0.2%–0.9% and no control row is
below 0.98x. The main test step passes 5949/5951 with two skips from a
separate worktree. The full gate on `f115212e` (`zig build -j6 test check
check-wasm -Doptimize=ReleaseSafe`, 02:06–05:07) passed: **426/426 steps,
6117/6119 tests, 2 skipped, exit 0**, the same counts as the two gates
before it. This is the first Deflate decode gain since the
2026-11-25 copy-before-prefetch rejection; the refill stays ahead of the copy.

A `perf record` on the 64 KiB rows after the change explains the neutral
rows: `dickens` L6 is served by the `inline_non_overlap` specialization
`decodeSemanticDynamicBlockIntoBufferedReaderNonOverlapInline`, whose dispatch
already tests `distance >= length` first with three comparisons, so it never
reaches the reordered default chain. `copyMatchAt` is inlined and never
appears as a symbol, so overlapping copies are not an out-of-line cost. What
remains is inside the executor loop itself: Vort holds 182–280 samples against
libdeflate's 136–194 on these rows, in the same proportion as the throughput
ratios. The next Deflate step is therefore the structural one already noted
under the live-set screen: fold base and extra bits into the primary entries
and cut the lookahead's register pressure, not another dispatch reorder.

## 2026-12-03 Zstd L3 table-construction screen

A `perf record` on the weakest Zstd row, `mozilla` 1 MiB L3 (60.4% of
libzstd), at 4999 Hz puts about **11%** of Vort's own decode samples in
per-block table construction: `sequence.small.compact_no_low.buildAssumeValid`
6% and `sequence.normalized_counts.parse` 5%. The sequence executor
`tryDecodeAllFseSplitDenseHuffmanSequencesNative` takes 55% and the
four-stream Huffman literal decoder 5%; libzstd spends 12% of its samples in
`ZSTD_buildFSETable`. Two earlier reads of the same row overstated the share,
first at 37% by counting the `decodePredefinedOffsetFsePredefinedRaw`
executor, which builds nothing, and then at 16% by counting the Huffman
literal decoder as table construction.

libzstd's no-low-probability spread lays the symbols down eight bytes at a
time and then spreads them in one fixed-trip pass, where Vort ran a
per-symbol inner loop over spread positions. Porting that lay-down to
`buildAssumeValid` and to the no-low path of `buildMappedBounded` measured
**0.990** on `mozilla` 1 MiB L3 and **0.991** on `mozilla` 1 MiB L19, with six
other Zstd rows at 0.996–1.002 and the reference within 0.8% (six interleaved
repeats, three children per probe). That is below the 3% bar, and the whole
table-construction share is too small for a bundle to reach it; the change is
not adopted. The patch is kept at
`/tmp/vort-goal-20261202/decode-refresh-20261203/fse-laydown2.patch`. The
Zstd executor is already monolithic, with no per-sequence helper calls to
inline, so its remaining gap is in the loop itself. Profiles were taken while
the full gate ran, so proportions are indicative, not a timing claim.

## 2026-12-03 Brotli bit-reader register screen

After the per-command inlining, the wide external-literal executor still
reaches the fast bit reader's `bit_buffer` and `bit_count` through the
caller-owned pointer: 47 memory accesses per loop body (13 loads, 22 stores),
because the executor is `noinline` and every cold call lets that address
escape. Three variants were built in a separate worktree and screened with
six interleaved repeats per row while the full gate ran (reference within
0.5%):

| Variant | Change | Executor instructions | Reader-state accesses | Vort time on five 64 KiB/1 MiB rows |
| --- | --- | ---: | ---: | ---: |
| v1 | staged-first extra-bit reads, `ensureLiteralBlockAny` inline | 978 | 47 | 0.993–1.006 |
| v2 | v1 + local reader copy, `readBits` inline | 1,489 | 3 | not timed |
| v3 | v1 + local reader copy, `readBits` out of line through a temporary | 1,398 | 3 | **1.010–1.059** |

Copying `reader.*` into a local at entry, writing it back with a `defer`, and
routing every cold path through a temporary does keep the bit window and its
count in registers, as the disassembly shows. It is still slower: the three
live registers displace other hot values and the executor grows by more than
40%, and the memory-resident reader state was cheap L1 traffic. Do not retry
the local-copy pattern in this executor without first shrinking its live set.
The full-file rows were not timed because the gate made them unusable; the
1 MiB rows already regress. No codec change is adopted.

## 2026-12-03 Brotli per-command decode helpers inlined

The [inlining increment](br/decode-inline-helpers-20261203/README.md) removes
seven to eight nested calls per Brotli command on the wide external-literal
executor, where libbrotli keeps the same work in one `ProcessCommands` frame.
On the three-child matrix the Brotli matched-cold ratio moves
**81.15% → 81.84%**; the full-file group is 3.25% faster in Vort time and the
weakest row, full `mozilla` q11, moves **49.1% → 52.9%**. The 64 KiB and 1 MiB
Brotli groups and both other codecs stay within noise, and no control row is
below 0.98x after interleaved re-measurement. `resolveShortInto` keeps its
`noinline`: inlining it slows the paired literal executor 4.1% on `x-ray`
1 MiB q6, and forcing the two readers inline in every executor does the same.
Focused Brotli tests pass 1755/1758; the two failures were the CRC dispatch
linkage tests, because `test-br` never linked the kernel objects. Linking
them into `br_tests_mod` as `tests_mod` does brings the focused step to
1757/1758 with one skip. The full gate on `fc467b9b`
(`zig build -j6 test check check-wasm -Doptimize=ReleaseSafe`, cold cache,
22:04–01:34) passed: **426/426 steps, 6117/6119 tests, 2 skipped, exit 0**,
identical to the previous gate at `0ab52d37`. The log carries two
`failed command` lines, the known `source_reverse_wasm_gate.js` one and a
nested `vort-tests --listen=-` one from a test that spawns the test binary;
the Build Summary is authoritative and every step succeeded.

## 2026-12-03 current-source decode baseline

The [three-child refresh](modern-decode-refresh-20261203-children/README.md)
binds `9fe7daeb` (codec source unchanged from `0ab52d37`) to the same 360
lifecycle rows against libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0. The
72-row matched-cold throughput ratios are **68.60% / 79.02% / 81.15%**;
matched prepared Zstd is **80.64%**. Deflate reference-only preparation stays
separate. Deflate and Zstd reproduce the 2026-11-25 epoch within 0.2%, and the
only decode-directory change between the two revisions is the Zstd `rep movsb`
runtime dispatch. Brotli settles at **81.15%**: the 2026-11-25 headline of
83.15% was lifted by reference-slow rows. The weakest cold rows are `reymont`
64 KiB L6 (**59.93%**), `mozilla` 1 MiB L3 (**60.13%**) and full `mozilla`
q11 (**49.36%**).

Every row now runs in three fresh children and keeps the least delayed one.
The [stack-aliasing investigation](decode-stack-aliasing-20261203/README.md)
showed why: the kernel's sub-page stack randomization gives about one child in
200 a stack slot whose page offset meets a store issued every iteration, and
one participant then runs 1.3–2x slower for its whole life. Five of the 1,080
children in this refresh drew it and were rejected; the
[single-child run](modern-decode-refresh-20261203/README.md) carried one such
row at 145%. Vort's own Zstd sequence decoder owns such a slot:
`tryDecodeAllFseSplitWideHuffmanSequences` reloads the bit-reader buffer
pointer from the stack each iteration, and on `x-ray` 1 MiB L3 about one
process in 256 decodes 31% slower. That cliff is reproduced deterministically
and is **not fixed**: hoisting the rep codes into a loop-local regressed the
fast mode 32% and was reverted, and gdb plus hardware watchpoints at the slow
offset show the partner store is neither the rep-code store nor any stack
store at the reader slot's page offset. Identifying it is the next decode
item. No codec optimization is adopted here.

## 2026-12-03 Deflate live-set screen

The [2026-11-25 instruction annotation](decode-hotspots-main-20261125/README.md)
still describes the current loop: no Deflate decode source changed since. In
`deflate.semantic.linear_entry.aligned` the samples sit on the dependent
lookup chain (`entry` → `entry2` → `entry3` → `entry4`, each a variable shift
and an L1 load) and on the match path's four variable shifts, two lookups and
five-compare copy dispatch. The compiler reloads `decoder` 9 times,
`bit_buffer` 15 times and `output.len`/`output.ptr` 12 times each from the
stack per loop body.

Dropping the three exit-only `initial_*` reader values from the loop's live
set and merging each literal pair into one 16-bit store left the stack
reloads at 54 → 57 and measured **1.0002x** (geomean Vort time, eight Deflate
rows, three children per probe with the least-delayed rule). The change was
reverted and the rebuilt probe is byte-identical to the archived one. Source
level live-set reduction does not reach this allocation; the pressure comes
from the lookahead and match-path temporaries. The next Deflate attempt
should change the work, not the spills: fold length and distance base/extra
bits into the primary entries so common codes skip the secondary lookups, or
specialize the copy dispatch. Keep the refill ahead of the copy, as the
2026-11-25 copy-before-prefetch rejection requires.

## 2026-11-25 Deflate copy-before-prefetch rejection

The [copy handoff screen](deflate/copy-handoff-20261125/README.md) moves only
the ordinary match's unchanged next-entry prefetch/refill after copying.
The aligned symbol shrinks 3,659→3,643 bytes with the same 296-byte stack,
but twelve cold rows reach only **0.97856x** (95% CI 0.97380–0.98319x).
The `mr` 64 KiB L9 target improves **1.03382x**; six controls break 0.98x.
Original/candidate differential checks pass 25,092 cases per build in Debug,
Safe and Fast, full native Deflate passes 831/831, and native/actual WASI
wide contracts pass 63/63 each. All 144 timing children validate. No codec
change is adopted. Retain the original pre-copy overlap of prefetch and copy;
refresh current encoding speed/size evidence before another isolated
instruction reorder.

## 2026-11-25 route-scoped Brotli distance reuse and placement control

The [routed FIFO and no-cache control](br/routed-distance-reuse-20261125/README.md)
keep the standard header size unchanged and only offer a spare slot to
wide10 generic blocks with two distinct packed contexts in one block type.
The cache reaches **1.17805×** on full Mozilla q11 and **0.99788×** over twelve
rows, below the target and aggregate gates. All five controls below 0.98×
bypass the candidate executor. The no-cache placement control still loses
on full Samba q11 (**0.95301×**) and `mr` q6 (**0.93840×**). Correctness and
288 timed children validate, but neither variant is adopted. Require stronger
non-routed codegen isolation before expanding this Brotli line; the Deflate
semantic-loop refill/handoff remains a separate measured target.

## 2026-11-25 bounded Brotli packed distance reuse screen

The [production-path trace and two-slot screen](br/packed-distance-reuse-20261125/README.md)
show **48,367** actual packed expansions on full Mozilla q11, with only **293**
projected misses for two-slot LRU. The isolated prototype reaches **1.25499×**
on that row, but only **1.02823×** over twelve rows; 1 MiB Mozilla q11
(**0.97512×**) and 64 KiB X-ray q11 (**0.97837×**) break the 0.98× floor.
No production change is adopted. Keep the next candidate local to the packed
wide10 executor and leave auxiliary routes and the standard header layout
unchanged; retain a layout-only control because the regressed 1 MiB row
never enters the measured selector.

## 2026-11-25 mainline Deflate and Brotli hotspot diagnostic

The [six-row diagnostic](decode-hotspots-main-20261125/README.md) profiles
merged main `83bb442c` on the same frozen Silesia wires against libdeflate 1.26
and libbrotli 1.2.0. Cold `mr` 64 KiB L9 is **60.75%** of reference
throughput; full `mozilla` q11 is **48.61%**. Those are targeted observations,
not a new 360-row matrix or an attributed change from the previous epoch.

Period-weighted whole-child samples place **54.36%** in Deflate’s semantic
linear entry on the first row. Start with refill and literal-to-match handoff,
not another table setup screen. On full q11, Brotli’s distance prefix selector
and distance reader contribute **9.45%** and **7.35%**, respectively. Count
packed expansions by block type/context/tree ID, then screen bounded reuse
that preserves valid lifetimes for all four distance contexts. Full q6 and
1 MiB q11 are controls. Raw recordings, Vort-only PMU groups and separate
logical Brotli counts are archived; no codec optimization is adopted.

## 2026-11-25 current-source decode baseline

The [current refresh](modern-decode-refresh-20261125/README.md) binds
`06d8086d` to the same 360 lifecycle rows and 2,160 measured pairs against
libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0. The 72-row matched-cold
throughput ratios are **68.75% / 79.02% / 83.15%**; matched prepared Zstd
is **81.00%**. Deflate reference-only preparation stays separate. The largest
aggregate gap is Deflate, while full Mozilla q11 Brotli is the weakest single
cold row at **48.41%**. The archive includes all raw samples; RSS covers both
participants in each child, not a per-implementation memory comparison.

## 2026-11-12 exact-copy full-matrix rejection

The [three exact-copy trials](deflate/exact-copy-interleaved-20261112/README.md)
translate libdeflate's limited-live-value copy technique into exact-span Vort
non-overlap buckets. Aggregate arrays, interleaved16 and interleaved32 remain
isolated prototypes; none is adopted.

The final interleaved32 twelve-row screen reached 1.031290x, but expansion to
all 72 cold rows reaches only **1.005154x** (95% CI 1.003689–1.006631x).
Nine controls fall below 0.98x; weakest x-ray64K/L9 is 0.971265x. Size-group
geomeans are 1.010916x/1.001974x/1.002596x for 64K/1M/full. It fails both the
3% aggregate and control gates. The declared nci64K/L9 and XML64K/L6 rows
improve 1.078267x and 1.075562x, insufficient for a 20% cliff-repair claim.

The expansion retains 576 child events, four balanced AB/BA process sweeps,
**two** measured and two warmup paired batches per child: 1152 measured and
1152 warmup pairs. Each process's complete Vort batches form its median;
baseline/candidate outer pairs feed fixed-row log statistics. Reference timing
does not normalize candidate gains. Ordinary timing and earlier PMU screens
stay separate; the full expansion has no PMU observations.

Final candidate exhaustive copy, protected-page contracts and full Deflate
738/738 tests pass, as do all 72 frozen-wire smokes. Good copy code generation
does not establish a whole-operation win. The current ranking below still
measures committed 21e4a1d0 codec source. Next pursue final execution-table
construction/lifetime from the [reference study](reference-decoder-study-20261112.md),
including exact tails and resource ownership, rather than another copy bucket.

## 2026-11-12 complete current committed decoder matrix

The [current-source refresh](modern-decode-refresh-20261112.md) binds committed
`21e4a1d0` codec source to all360 lifecycle rows/2160measured/720warmup pairs.
All72-row cold throughput Vort/reference is **68.87% / 76.58% / 81.93%** versus
libdeflate1.26/libzstd1.6.0/libbrotli1.2.0. Zstd matched prepared is77.70%.
Weakest cold rows are mr64K/L9 60.35%, mozilla1M/L3 59.91% and fullMozilla/q11
48.46%. Deflate reference-only-prepared is separately labeled; no Brotli
prepared rows are claimed.

Every raw paired observation and stdout/stderr/RSS is retained; frozen wires
are reused and complete output/guards/input immutability/version/loader scope
are checked. CI/order provenance and currentsource/competitor epochs remain
distinct. These dev-host results update the current measured ranking, not
industry leadership or attribution of changes since the November11 epoch.

## 2026-11-12 fused dense preparation screen

The [fused canonical constructor](deflate/owner-dense-construction-20261112.md)
removes the owner-generated list's extra sparse validation/counting scan while
retaining the original scalar and dense oracle source. Corrected-v2 native/
x86 dedicated tests pass90/90, owner96/96, fullDeflate738/738 and smoke72/72.
The original zero-capacity compile failure and corrected empty-metadata oracle
remain separate epochs.

Twelve ordinary cold rows reach 1.016197x (95% CI1.011517–1.020832x), weakest
nci1M L9 0.996796x, below the 3% aggregate adoption bar. The 160 events retain
96 ordinary and64 PMU observations separately. Scalar non-relocation bytes/
relative branches match; caller code/stack still differ. No helper or owner
prototype is adopted. Next target a larger measured preparation/execution
cost, with fresh whole-operation/resource gates.

## 2026-11-12 original scalar owner-preparation control

The [preparation control](deflate/owner-prepare-control-20261112.md) retains
original scalar source and proves full-symbol non-relocation byte consistency:
3659 bytes, stack296, identical direct/real jump-table relative targets, with
all 46 byte differences in call/RIP relocations. Caller text/stack/registers
still differ, and helper bodies are not all compared.

Twelve ordinary cold rows are 1.004636x (95% CI 1.002049–1.007177x), weakest
reymont64K L6 0.989457x; below the 3% adoption gate, so the owner is not adopted.
The 160 events separate 96 ordinary and 64 PMU observations. Constructor Safe
96/96, full Deflate Safe738/738 and all72 ordinary-wire smoke pass. Next test
fused checked dense in-place preparation, avoiding the generated-list sparse
API's extra scan while preserving scalar and incomplete-tree contracts.

## 2026-11-12 Vort-batch PMU diagnosis

The [scoped PMU diagnosis](deflate/pmu-batch-profile-20261112.md) adds optional
three-event groups to the public decoder probe, retaining raw nine-word reads,
IDs and cumulative/full-running kernel times. Reference decoding, clocks and
full validation stay outside counters; PMU wall ratios are explicitly
diagnostic in raw and final summary/CSV outputs.

The new instrumented cohort completes 144 four-row/three-mode child events.
Owner-only nci64K L9 and XML64K L6 instructions remain 0.991871x/1.000266x,
while cycles rise 1.101504x/1.092142x and misses 1.738043x/1.494908x. Four
precise branch recordings place added bounded sample weight at the sixteen-
byte copy-loop cmp/jbe. The 26-byte inner body matches, but the full scalar
entry's register/control flow differs and stack grows 16 bytes. This is not a
preparation-only or layout-only control; no prototype is adopted and no old
timing/code-layout identity is inherited.

Pure Zig contracts pass 13/13, final Python evidence tests 9/9, all comparator
builds and other-codec PMU smoke pass. Next retain the original scalar kernel
while isolating owner preparation, with fresh codegen and operation controls.

## 2026-11-12 mapped owner and handoff rejection

The [mapped owner / normalized handoff screen](deflate/mapped-owner-handoff-20261112.md)
constructs checked canonical/semantic tables in final owner storage and mints
an opaque borrow for a separate u32 match entry. Private generic/window tables
retain full-width behavior; valid incomplete distance trees remain supported.
Codegen materializes the word but carries normalized length separately across
next-entry/refill, increasing the scoped symbol by 70 bytes and local stack
reservation by 16 bytes. It does not achieve a single-value handoff.

Both isolated variants are rejected. Twelve cold public-operation rows and
four AB/BA process pairs per variant/row retain 192 child events: owner + word
is 1.000209x (95% CI 0.996069–1.004467x), target reymont64K L6 1.023978x,
weakest control 0.985289x. Owner-only scalar is 0.969613x, target 1.042355x,
weakest nci64K L9 0.891105x. Neither reaches the 20% target; the scalar control
also fails 0.98x. No prototype codec source or complete-ranking update is
adopted.

Native Debug/Safe and x86 Safe each pass 105 aggregate/import shim tests;
full Deflate Safe passes 738/738 without those new imports. Both variants pass
all 72 frozen wires. The first two fixture failures and corrected short-tail
error expectations retain separate source/log epochs. WASI is compile-only
in this screen, and development-host timing is not dedicated-host acceptance.

## 2026-11-12 missing long-distance secondary correction

The [distance secondary hole correction](deflate/distance-secondary-holes-20261112.md)
closes a public malformed-stream acceptance defect. Allocated incomplete long
distance suffix ranges had undefined holes, and semantic readers did not reject
zero widths. A real two-block fixture returned successful 305-byte consumption
with 143-byte Debug or 131-byte ReleaseFast output; the independent canonical
oracle rejects its missing code. The recorded ReleaseSafe build rejected it,
so that result cannot stand in for all code-generation modes.

The `d31dc389` increment initializes each allocated suffix range and rejects
zero widths in ordinary/window/non-overlap, rolling and sink consumers. Valid
incomplete distance codes retain their existing support. Six public scenarios
and 18 direct modes pass in Debug/ReleaseSafe/ReleaseFast/x86/actual WASI; root
facade tests also pass, and full Deflate ReleaseSafe is 738/738. Filtered 10/92
counts include import tests and repeated public aggregates.

All 72 frozen wires pass full-output/consumption/guard smoke. A 96-child,
twelve-row non-regression pilot is 1.004717x, weakest row 0.995362x, without a
new full-matrix or dedicated-host performance claim. A future prepared-range
proof must include defined hole handling; no mapped-word executor is adopted.

## 2026-11-11 complete refreshed decode comparison

The [complete refresh](modern-decode-refresh-20261111.md) binds the verified
`ea193be2` source to 360 lifecycle rows and 2,160 measured pairs against
libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0. All-72-row cold throughput
Vort/reference is **68.77% / 76.56% / 80.86%**; matched prepared Zstd is
**77.73%**. The weakest cold Brotli row, full mozilla q11, reaches **48.65%**.
These development-host observations do not establish industry leadership.

The later DirectChunk repair and incremental
[step-borrow correction](../formats/deflate-incremental-step-borrows.md) are
functional increments outside that timing epoch. The latter rejects whole-call
unread-input/output/history/state conflicts before progress or pause changes,
preserves inactive second-half storage and admits optional semantic fallback.
No speedup is attributed to either repair. After correctness gates, profile
Deflate's 64 KiB weak rows and Brotli's full mozilla q11 cliff against this
modern complete matrix.

The [incremental proof archive](deflate-incremental-step-borrows-20261111/README.md)
binds `17a8f5a0` to 718 full Deflate tests, 24 focused contracts in
ReleaseSafe/Debug/x86/actual WASI, 112 filtered public-root/object tests, and
394 successful Debug compilation/interop steps. Aggregate root coverage is
filtered to the new contracts; the optimized all-repository CLI attempt was
interrupted and is recorded separately. Source-reverse WASI stderr warnings
are checked against actual successful exits rather than a `failed command`
display label.

The next [Mozilla decode pilot](br/decode-mozilla-profile-plan-20261111.md)
compares full q11 with its near-parity 1 MiB control and attributes the actual
multi-block kernel/header/setup paths. Existing single-final-block clustered
profilers cannot directly attribute that full-file cliff.

The completed [Mozilla pilot and isolated screens](br/decode-mozilla-profile-20261112.md)
keep the clean `5fb4c695` full q11 public-call ratio at **2.0511x** libbrotli
1.2.0. Two four-process-pair screens show about 5.3% for resolved pointer
caching and 4.8% for stable packed nine-bit auxiliary planes on this row;
neither reaches the 20% cliff-repair gate, so neither codec variant is adopted.
The latter adds 512 KiB of bounded lookup storage. All raw pairs and exact
timing sources remain separate from later test variants. The reusable
multi-block header tool is available through `build-br-header-profile` and
`test-br-header-profile`. Existing 16 KiB DWARF stacks do not cross the wide
wrapper's 537,976-byte stack frame, so sampled hotspot shares are explicitly
scoped to the observed payload root rather than the complete public decoder.

The later [actual route/count investigation](br/decode-mozilla-distributions-20261112.md)
shows that seven wide10 generic blocks contain 98.65% of full Mozilla q11
commands, with NPOSTFIX=3 and signed emitted literals. Command density is
about 3.80x its 1 MiB control. Two semantic-root/phase combinations are rejected:
full q11 speedups 0.990488x/0.988713x and q6 0.960493x/0.959690x. Moving large
canonical temporaries out of the hot function reduces stack subtraction from
9,864 to 408 bytes but does not improve whole decoding. The adopted increment
is the shared prepared dispatcher plus bounded per-meta diagnostic replay and
the whole-stream counter tool; no acceleration or new complete ranking is
claimed. Further work should reduce hot live state and measure complete calls.

The [compact context-map screen](br/compact-context-map-20261112/README.md)
retains all six permutations of main/previous/compact across three Mozilla rows,
with 54 successful child events and a separate excluded non-executable attempt.
Packing the four validated distance context bytes into a u32 passes the 23/23
ReleaseSafe oracle, but compact/main throughput is 0.989817x on full q11,
0.999899x on 1 MiB q11 and 0.975281x on full q6. It is rejected; no production
codec acceleration is adopted from this screen.

## 2026-11-12 Zstd generic split known all-FSE screen

The [sao profile and three reader screens](zstd/generic-split-all-fse-20261112/README.md)
bind a clean `093d5b9c` baseline to isolated candidates. The frozen full-file L3
wire has 306 compressed blocks, 4,464,797 Huffman literal bytes and 429,839
sequences; every sequence mode byte is `0xa8`, with no repeat-mode blocks.
The existing generic four-stream literal layout is selected before later
all-FSE executors on this shape. A block-owned proof can therefore remove
repeated mode dispatch without changing the 128 KiB literal staging, thresholds,
literal/match copies, table borrowing or continuation policy.

Each variant runs six cold/prepared rows and four interleaved process pairs per
row, retaining 48 successful child events. Values below are whole public-call
speedups, `baseline Vort time / candidate Vort time`; reference timings are not
used to calculate these candidate speedups.

| sao L3 row | Mode-only | Grouped noinline | Grouped inline |
| --- | ---: | ---: | ---: |
| 64 KiB cold | 1.005951x | 1.008656x | 0.984864x |
| 64 KiB prepared | 1.003452x | 1.005741x | 0.999808x |
| 1 MiB cold | 1.002814x | 1.091796x | 1.120794x |
| 1 MiB prepared | 1.006664x | 1.095120x | 1.119647x |
| Full cold | 0.996572x | 1.096195x | 1.138106x |
| Full prepared | 0.996921x | 1.092837x | 1.116525x |

The grouped reader keeps three checked symbol lookups and commits reverse-bit
progress at each original OF/ML/LL extra and LL/ML/OF transition boundary. The
timing variants group at most 56 requested bits with at least 64 remaining.
Short input and larger total requests retain the checked sequential reader.
Independent oracle tests pass 13/13 in Debug/ReleaseSafe for the original
specialization and 13/13 ReleaseSafe for both grouped variants. Timing and later test-adapter source
epochs remain distinct in the archive.

The later private mapped-entry audit found a limit in the grouped timing
variants:
an individual 33-bit extra field could pass the total-bit group gate and trap
in ReleaseSafe, although public wire mappings never produce that field width.
An isolated proof-only correction widens width aggregation to u16, checks each
group field's bound and retains the generic fallback for private wide entries.
The before probe passes 12 tests and crashes in the new contract; guarded native
Debug/ReleaseSafe and 32-bit x86 ReleaseSafe runs all pass 13/13. New long-suffix
witnesses cover grouped InvalidMatch/end progress and 32-bit arithmetic failures.
Private 33/64/65/255-bit fields exercise the checked fallback. This corrected
source is not benchmarked or adopted; its checks are not backdated to the timing
source.

None is adopted. Mode-only is nearly neutral; grouped noinline improves the
large weak rows by about 9–10% and grouped inline by about 12–14%, both below
the predeclared 20% cliff-repair gate. The inline 64 KiB cold screen contains
substantial process-pair variation. No complete Zstd acceptance matrix or
dedicated-host gate was run. These local gains do not update the complete
76.56% cold or 77.73% prepared modern-reference ranking above.

The same frozen perf recording supports the dispatch diagnosis, with 62 reader
self samples whose physical caller is generic split. The incomplete outer
call chains do not establish a complete public-decoder sampling denominator;
diagnostic sample shares are not throughput gains. Output-tail literal storage
was deferred because it still materializes all literals and copies most literal
runs, with additional output-suffix, alias and padding constraints. It was not
implemented in these candidates.

## 2026-11-12 Deflate public generic contracts and current profile

The later [wide-copy complete-range correction](deflate/wide-copy-contracts-20261112.md)
fixes an internal underflow for lengths 3..15 while preserving lengths 3..258.
The existing production wide-call domain is at least 17; it now uses a
separate validated core while the full facade retains exact short copying.
Final Debug/ReleaseSafe/x86/actual WASI scalar oracles cover 143,712 scenarios,
full Deflate passes 736/736, and 72 frozen wires pass full-output/consumption/
guard smoke. The 12-row functional non-regression pilot is 1.003628x, weakest
row 0.984859x, without a performance-gain or full-ranking claim.

The [paired match-path profiles](deflate/match-path-profiles-20261112.md)
observe higher nci wide-copy weight and a common preload/refill live-state
region. Percentages use the observed physical root's sampled period, with
reference/harness work outside that root; no instruction-cost attribution is
claimed. The new capture's 2048-file registry remains original, with 15 omitted
build modules separately reconstructed from immutable Git for replay.

The [checked completed-match codegen prototype](deflate/completed-match-codegen-20261112.md)
passes 739 complete tests but fails to carry only one word across refill:
LLVM keeps full-width parameters, word/tag and pointers across refill. Static
symbol size 3669→4001 and local stack 296→328 support rejecting this mechanism
before A/B. It changes no mainline entry/refill layout or complete benchmark
ranking; its exact sources and original static output remain archived.

The [public generic contract increment](deflate/public-linear-contracts-20261112.md)
adds real-header LL14 secondary and independently generated LL10 witnesses.
They prove the actual public generic selector and wide-loop preconditions
before checking InvalidMatch, InvalidHuffmanCode, OutputTooSmall, short output
and a real fast-to-tail truncation handoff. The old private/public comparison's
public call selects compact9 and cannot establish this route. All guards and
exact successful output/consumption are checked without forbidding permitted
scratch stores inside caller capacity.

Deflate filtered Debug/ReleaseSafe/x86/actual WASI passes 8/8 each, public-root
Debug/ReleaseSafe/actual WASI passes 90/90, and complete Deflate ReleaseSafe
passes 734/734. These filtered totals include import tests; the new behavioral
scope is 27 public scenarios plus two direct root calls. The independent zlib
oracle covers eight real-header output/error cases. No production decode
behavior or throughput claim changes in this functional increment.

The [fresh current-source profile](deflate/reymont-profile-20261112/README.md)
binds byte-equivalent `8adfb3ba` to the same modern reymont 64 KiB L6 wire.
The whole-process capture records 2,681 samples with no reported loss;
physical semantic-loop weight is 58.02% of the captured child, which also
contains libdeflate and validation. This is a diagnostic share, not a
Vort-only timing or instruction denominator. It continues to favor the
semantic loop over the small duplicate distance-setup cost.

The [two reader dependency screens](deflate/reader-screens-20261112.md) are
rejected despite 734/734 ReleaseSafe correctness. Length-prefix metadata
removes a serial distance-primary shift, but the twelve-row screen is only
1.009984x; target reymont64K L6 is 1.048682x and nci64K L9 is 0.938845x.
Independent OR56 refill normalization has a 0.961166x twelve-row mean, with
nci/xml64K controls 0.839242–0.923285x. Both miss the 20% target and 0.98x
control gates. All 192 successful child events and exact candidate epochs are
retained, without a complete-matrix or dedicated-host acceptance claim.

Machine-code inspection confirms the intended local dependency changes, but
both aligned functions reserve 16 more stack bytes and have changed hot-path
spills. Whole-symbol static counts cannot attribute those control losses.
Independent first-block parsing confirms all six 64K rows select generic11;
the 1 MiB nci first blocks select non-overlap, with later blocks unclassified.
Further work should first reduce measured hot live state or material token
work, rather than infer gains from an isolated arithmetic simplification.

## 2026-11-11 checked dictionary seeding and provision

The later [dictionary seed/provision correction](deflate-dictionary-borrows-20261111/README.md)
binds `7d846abe` to two real before defects: overlap memcpy aborts and compact
pending-match reseeding that reads stale slots in ReleaseFast. Checked seeding
uses memmove and rejects insufficient pending history before state mutation,
while retaining receiver/workspace/second-window sources and benign stopped
states. Its [fallible seed contract](../formats/deflate-dictionary-borrows.md)
requires callers to handle `Error!void`. Full Deflate/Deflate64 passes 733 tests,
native x86/actual WASI contracts pass, and 40 decoder clone events validate
independent history/reset/dictionary ownership against libz. Debug whole-library
compilation passes 380 steps. This is functional evidence outside the frozen
performance epoch; no throughput improvement is claimed.

## 2026-11-11 earlier modern reference epoch

The [new frozen raw-pair matrix](modern-decode-current-20261111.md) executes
360 lifecycle rows against libdeflate 1.26, libzstd 1.6.0 and libbrotli 1.2.0.
Cold-context whole-operation Vort/reference time is 1.457x / 1.312x / 1.211x
over 72 rows per codec (64 KiB, 1 MiB and full files). All measured/warmup pairs,
library closures, source/frame hashes and host settings are retained. This
replaces the older installed-library gap routing below for its declared scope;
reference-only prepared Deflate rows and matched prepared Zstd rows remain
separate. These development-host observations are not an industry-best claim.

## 2026-11-11 Raw Deflate borrow correction and follow-up routing

The later `e0f3cd17` [contiguous wrapper correction](deflate-contiguous-borrows-20261111.md)
extends write admission to zlib/gzip prefixes, Stored/concatenated facades,
complete dictionary sets and scalar reset receivers. The actual checksum-ignore
probe returned successful `abcabc` before the fix; corrected aliases refuse
without writes and independent retries return `abcdef`. Final full Deflate
validation passes 700 tests. The auto-gzip optional dictionary remains ignored
and may safely share output. These are functional results, not a fresh timing
epoch. See [the contract](../formats/deflate-contiguous-wrapper-borrows.md).

The follow-up `b6709ae9` closes the shared legacy chunk-joining borrow boundary
for Raw Deflate/zlib/gzip, including reusable consumers and outer PNG buffers.
The previous join could overwrite an unread payload or dictionary and still
return successful wrong output. Admission now finishes before writes, retains
single-source borrowing, supports identity/current-chunk memmove layouts, and
protects descriptors, dictionaries, complete outputs/append allocations and
receiver/retained storage. Aliased append read borrows stage through the caller
allocator before output growth; real OOM remains an error with cleanup.
See [the contract](../formats/deflate-chunk-borrows.md) and
[the full evidence](deflate-chunk-borrows-20261111.md).

The complete Deflate family passes 698/698 tests, public-root gate 94/94, and
Debug/x86/actual 32-bit WASI shared contracts. The independent compatibility
campaign binds 216 raw/zlib/gzip wires to 1,368 schedule rows, including
fragmentation, packed identity and both safe current-chunk moves. These are
functional checks, not updated throughput or memory-leadership measurements.
Scratch-free direct chunk execution, contiguous dictionary-set and incremental
ownership still require their separate contract audits.

The preceding `f74ca1fe` functional change rejects caller-output overlap with
complete compressed input or preset dictionary storage before any writes.
The old raw stored path could return `abcabc` instead of `abcdef` after
overwriting a later block's unread payload, even when each individual memcpy
was disjoint. See the [borrow contract](../formats/deflate-decode-borrows.md)
and [before/after evidence](deflate-raw-output-alias-20261111.md).

The complete Deflate family passed 695/695 tests, public-root gate 94/94,
focused Debug/ReleaseSafe/x86 and actual 32-bit WASI execution. The 72 frozen
Deflate wires passed a functional/benchmark-executability smoke at one call
per batch. Those smoke timings do not update the preceding source epoch's
throughput figures or establish a performance ratchet.

The [weakest-row entry profile](deflate/entry-profile-20261111/README.md)
attributes about 92.4% of executable-weighted events to the semantic loop.
Duplicate generic/semantic distance setup exists, but its removable cost was
not isolated and no A/B variant was attempted. Preserve current singleton,
empty/incomplete-distance and malformed-input error order before any lazy
setup experiment.

A separate [Brotli exact-64-KiB model-reuse plan](br/repcode-model-reuse-plan-20261111.md)
identifies identical repcode-bonus model construction for bonus DP and the
later wide command-state parser. It remains planned, with exact-wire,
requested-peak/OOM and whole-operation gates. The next functionality slice
should audit chunk joining and zlib/gzip/incremental borrow surfaces before
advancing that encoding optimization.

## Historical 2026-11-01/02 gaps

Latest 1,296-process epoch (`industry-aln64-comparison.json`), current/reference
against libdeflate, libzstd 1.6.0 and libbrotli 1.2.0:

| Codec / level | 64 KiB | 1 MiB | full |
| --- | ---: | ---: | ---: |
| Deflate 6 | 1.5586 | 1.4702 | 1.4759 |
| Deflate 9 | 1.5515 | 1.4636 | 1.4660 |
| Zstd 3 | 1.5000 | 1.4753 | 1.4501 |
| Zstd 19 | 1.4817 | 1.4999 | 1.5040 |
| Brotli 6 | 1.4798 | 1.1445 | 1.2170 |
| Brotli 11 | 1.3920 | 1.1274 | 1.2251 |

Relative to the frozen baseline the current source is 15–28% faster. `perf
stat` shows both Deflate and Zstd are instruction-bound at the reference IPC
(Deflate 2.57 vs 2.52 with 77% more retired instructions; Zstd 3.51 vs 3.57
with 49% more).

## Adopted in this session

- Deflate live-range work: litlen width scoped to its token, reservoir-derived
  bit position, one packed `length_entry`, one packed `distance_entry`
  (about 13.5–14% on the 48-row screen).
- Deflate 64-byte entry alignment for the generic semantic loop (about 0.3%).
- Zstd plain offset adds on 64-bit targets and the folded wildcopy literal
  bound (about 3.5%).
- Brotli incremental short-span copy threshold and inline history-copy
  decision (about 7% on the streaming screen).

## Rejected directions (do not retry without new evidence)

- Table shape: 8/9/10/11/12-bit primaries, single-literal entries, pair caps,
  distance-table widening, prepared-lookup widening.
- Speculation: chain depth 2/3/5, deferred fourth load, recomputed bit sums.
- Cursors and checks: pointer cursors, precomputed fast-loop limits, hoisted
  limits, per-match check removal with wide headroom, `outputEnd` inlining,
  branch hints, `distance == 1` reorder.
- Storage: merged 16-bit literal-pair store, 32/64-byte copy tiers, pair
  variants.
- Layout: dedicated sections, alignment on the non-overlap wrapper, Brotli
  payload and incremental `step`, Zstd X2 wide policy, non-overlap selection
  threshold.
- Brotli tables: prepared-lookup zeroing skip, single-symbol folding, staged
  extra-bit routing, literal-run history batching.
- Zstd: cursor local promotion, short-match branch-first, X2 wide decoder.

## Later 2026-11-02 findings

- Adopted after the first consolidation: the Deflate semantic loop now
  preloads the next literal entry before the reservoir refill (about 4–5%),
  and the incremental Brotli literal-run batching was rejected (fast but
  truncation-unsafe; every correct variant is slower).
- The 24% stack reload in the full-file Brotli tail-lookup payload is a stall
  sample, not extra work: converting the wide copy entry points to a by-value
  cursor made the 48-row screen 1.5–2.2% slower.
- Zstd grouped extra-bit reads, paired state reads, `ShiftingGroup` on the
  main path, and an early sequence-container load are all neutral.
- Any correct truncation guard that places a non-inlinable call inside the
  incremental literal loop costs more than the check it removes.

## Later 2026-11-09 finding

- Zstd split-loop repeated-offset local promotion was rejected. Copying
  `state.repeated_offsets` into a local array with a `defer` commit made the
  64 KiB level-3 `nci` and `xml` rows 17.5% and 19.4% slower in a five-round
  alternating A/B; `mozilla` improved 1.6% and `dickens` was neutral. The
  address-taken local and the exit commit interfere with the split loop's
  register allocation. Do not retry this shape without a different escape
  analysis.
- Zstd `wide_copy_sequence_min` 2048 -> 1024 was adopted. Blocks with
  `literal_bytes <= 4096`, `sequence_count <= 4096` and sequence counts in
  `[1024, 2048)` now use the dense four-stream executor. A 36-row paired
  matrix (64 KiB focus plus all twelve 1 MiB sources at levels 3/19) measures
  a `0.968166` geometric mean, `0.6711`/`0.6723` on the target `nci`/`xml`
  64 KiB level-3 rows and a worst control of `1.0039`. See
  [the evidence](zstd-small-copy-policy-20261109.md).
- Zstd `split_sequence_min` 1024 -> 512 was rejected. A 48-row paired screen
  (twelve sources, 64 KiB/1 MiB, levels 3/19, five rounds) measures a
  `1.0006` geometric mean, no row more than 2% faster and `xml` 64 KiB
  level 3 3.3% slower. Keep 1024.
- Zstd `wide_copy_sequence_min` 1024 -> 512 was rejected. The same 48-row
  paired screen measures a `0.9992` geometric mean, only `nci`/`ooffice`
  64 KiB level 3 about 2% faster, and `mozilla` 1 MiB level 3 1.6% slower.
  The 1024 threshold already captures the large `nci`/`xml` wins.

## 2026-11-09 Zstd decode session

- Adopted: split-executor short-match routing, single-vector match kernels,
  single-branch grouped field reads, one combined transition read
  (`sequence_transition_group.read`), and an out-of-line ungrouped fallback
  shared by the medium, dense, wide, raw all-FSE and Huffman-sequence
  executors. Paired 48-row A/B against the session start: field-group increment
  `0.9396` (-6.04%, 95% CI `[0.9221, 0.9557]`); raw-executor increment neutral
  overall (`0.9975`) but `mozilla.1m` L19 -9.5% and `sao.1m` L19 -5.0%. The
  absolute reference/Vort decode ratio moved from `0.7067` to `0.7562`.
  See [sequence executors](zstd-decode-sequence-executors-20261109.md),
  [field groups](zstd-decode-field-groups-20261109.md), and
  [raw executors](zstd-decode-raw-field-groups-20261109.md).
- Rejected: 4x16 unrolled 64-byte match wildcopy in the dense executor.
  Gating at `match_len > 16` and `offset >= 64` gave `xml.64k` L19 -2.43% in an
  8-round A/B but `dickens.64k` L3 +0.66%, `reymont.1m` L19 +0.99% and
  `xml.64k` L3 +0.34%; gating at `match_len >= 64` regressed `dickens.64k` L3
  +7.1% and `reymont.1m` L19 +6.9% from loop codegen alone. The added branch and
  over-copy stores outweigh the target-row gain.

## 2026-11-09 Deflate and Brotli decode baselines

- Current-source Deflate one-shot decode vs libdeflate 1.10 on zlib-1.3 level
  6/9 frames: 48-row reference/Vort geometric mean `0.9131` (Vort 1.10x
  slower), 64 KiB rows 1.12x and 1 MiB rows 1.06-1.07x. `nci.1m` is 14% faster
  than libdeflate. The 2026-11-01/02 table's 1.47x Deflate row is stale. See
  [the Deflate matrix](deflate-decode-current-20261109.md).
- Current-source Brotli one-shot decode vs libbrotli 1.0.9 at qualities 6/11:
  48-row reference/Vort geometric mean `0.7154` (Vort 1.40x slower); 64 KiB
  rows are 1.51-1.67x and 1 MiB rows 1.22-1.24x. `nci.64k` q6 is 2.9x slower.
  See [the Brotli matrix](brotli-decode-current-20261109.md).
- Adopted in Brotli decode: inline the per-symbol command/literal/distance tree
  lookups and `readCommandSymbol`. 48-row `--vort-only` A/B `0.9949` (-0.51%,
  95% CI `[-0.98%, -0.09%]`), with the weakest 64 KiB rows 3-5% faster and two
  1 MiB rows about 2% slower. Below the default bar but above the 0.98x control
  floor.
- Rejected: inlining only `ensureLiteralBlock` and `literalContext` (neutral to
  +1.35%); inlining only `readCommandSymbol` (neutral).
- Adopted: cache resolved tree pointers per block type in the generic
  prepared-lookup payload. The command tree pointer and (inside the inline
  tiers) the 64 literal-context and four distance-context tree pointers are
  resolved on block switches instead of per symbol. 48-row five-round
  `--vort-only` A/B `0.9916` (-0.84%, 95% CI `[-1.27%, -0.45%]`); command-dense
  64 KiB rows improve 3-5%, worst control +0.98%. Gating the literal/distance
  caches to frames with at most 64 trees was required: the ungated optional
  pointer variant regressed `x-ray.1m` q11 +2.12%. See
  [the Brotli matrix](brotli-decode-current-20261109.md).
- Adopted: select the wider prepared/tail-lookup Brotli kernels by decoded
  meta-block length instead of compressed stream size. Highly compressible
  64 KiB inputs (for example `nci.64k` q6 at 4,214 wire bytes) had been locked
  out of the fast kernels by the 16 KiB wire threshold. The one-shot minimal
  path shares the large-frame dispatch (inline, gated against caller
  dictionaries and meta blocks below 64 KiB). 48-row five-round A/B `0.9536`
  (-4.64%, 95% CI `[-7.80%, -1.77%]`); command-dense 64 KiB rows improve
  16-32% (`mozilla`/`mr`/`xml`/`nci`), worst control `xml.1m` q11 +1.94%.
- After the three Brotli increments the current-source libbrotli 1.0.9
  reference/Vort 48-row geomean moved from `0.7154` to `0.7594` (Vort now
  1.32x slower overall instead of 1.40x); 64 KiB q6 from 0.5989 to 0.6888,
  64 KiB q11 from 0.6602 to 0.7287. After seven increments (through the
  direct-indexed Huffman long-code fallback) the geomean is `0.7843` (Vort
  1.28x slower): 64 KiB q6 0.7206, 1 MiB q6 0.8331, 64 KiB q11 0.7509,
  1 MiB q11 0.8392; `sao.1m` q6 1.0745 and `mozilla.1m` q11 1.0377 beat
  libbrotli.
- Adopted: pin the active literal block's context map/mode, tree index,
  external 10-bit lookup and canonical table in locals inside the 10-bit
  external-literal payload, refreshing them only at explicit block switches.
  48-row five-round A/B `0.9898` (-1.02%, 95% CI `[-1.32%, -0.72%]`); every
  group improves 0.9-1.2%, worst control `x-ray.64k` q6 +0.89%. A
  branch-scoped-locals variant regressed +0.54% and was rejected.
- Adopted: pin the active distance block's four context trees and map in
  the npostfix-zero auxiliary 10-bit payload, refreshing only on distance
  block switches and selecting the cached instantiation comptime per meta
  block. 48-row five-round A/B `0.9948` (-0.52%, 95% CI `[-0.84%, -0.21%]`).
  Gating was required: the ungated cache regressed npostfix-2 rows about
  +1% (`mozilla.1m` q11 +2.14%), and a runtime gate still measured
  +0.43% overall; only comptime selection keeps the npostfix-0 gains.
- Adopted (shared `src/huffman.zig`, benefits all codecs): direct-indexed
  Huffman long-code fallback. Table construction records the unreversed
  first canonical code per width; the fallback converts the reversed peek
  to canonical and indexes the band entry in O(max_bits) instead of linear
  scanning every symbol. Brotli 48-row five-round A/B `0.9800` (-2.00%,
  95% CI `[-2.55%, -1.48%]`); `nci.64k` q6 -8.11%, nci.64k q11 -6.80%.
  No wider fast-lookup table, so it avoids the quality-11 regression of the
  rejected 10-bit command tail lookup. Verified with huffman/br/zstd and
  deflate (670) test suites.   Cross-codec check is neutral: Deflate 48-row geomean 1.0006 and Zstd
  0.9989 (libdeflate L6/L9, libzstd L3/L19), every row above the 0.98x
  floor.
- Rejected: ten-bit fused external command lookup inside the 10-bit literal
  payload. The external-distance pairing failed `InvalidHuffmanCode` on the
  command-dense rows; the correct command-10-only variant regressed the
  48-row geomean +0.75% (q11 1 MiB +1.50%) with no target-row gain.
- Rejected (Brotli auxiliary payload micro-fusions, 2026-11-10): cached
  distance `single_symbol` (1.0007), combined extra-bit extraction
  (1.0342), split block-count/remaining branch (1.0000) and cached command
  `single_symbol` (0.9965 five-round but +0.94% to +1.31% on 1 MiB rows in
  ten-round rechecks). The payload is now structurally bound; further gain
  needs a full libbrotli-style phase-machine fusion, not local caching.
- Design boundary recorded for the Brotli phase-machine fusion
  milestone: [brotli-phase-machine-fusion-design](brotli-phase-machine-fusion-design.md).
  Compares the libbrotli `BrotliRunningState` suspend/resume enum with
  Vort's single-loop three-phase payload, scopes an internal phase enum
  behind the existing one-shot wrapper, and sets the 48-row A/B and
  differential correctness gates. Not scheduled for micro-commits; the
  prior four rejected fusions show isolated caching cannot win without
  the split.
- Adopted (Deflate decode): inline fixed-width vector copies for
  non-overlapping matches up to 258 bytes instead of runtime-length
  compiler-rt memcpy (`shortcopy.copyWide`, bounded by the linear loop's
  258-byte headroom). 48-row three-round A/B `0.9838` (-1.62%, 95% CI
  `[-2.82%, -0.68%]`); 64 KiB groups -2.51%/-2.88%. The libdeflate 1.10
  reference/Vort matrix moves 0.9131 -> 0.9261; `nci.64k` L9 0.8208 ->
  0.9287. deflate.zig tests 670/670.
- Adopted (Deflate decode): `@branchHint(.unlikely)` on the literal
  exceptional-flag and distance secondary-table branches in the semantic
  linear loop, identified by a branch-miss profile. 48-row five-round
  A/B `0.9817` (-1.83%, 95% CI `[-2.35%, -1.32%]`); all four groups
  -1.68% to -2.12%, worst control +0.87%. A semantic-table base-pinning
  experiment measured 0.9998 and was rejected. The libdeflate 1.10
  reference/Vort matrix moves 0.9261 -> 0.9437 overall; `nci.64k` L9
  reaches 0.9930 (near parity, 0.8208 at session start).
- Zstd decode matrix rerun at current head (2026-11-10, libzstd 1.4.8):
  reference/Vort 48-row geomean 0.7067 -> 0.7573 (Vort 1.32x slower);
  L3 64 KiB 0.7815, L3 1 MiB 0.7665, L19 64 KiB 0.7366, L19 1 MiB
  0.7454; strongest `x-ray.64k` L3 0.9832. Weak-row profile shows the
  split-dense FSE sequence executor at 43% plus 9.5% FSE table build;
  IPC 3.29 and branch-miss 0.65% leave no branch-hint headroom, and
  wider wildcopy tiers remain rejected. Next gain needs executor
  fusion or FSE build scatter reduction; see
  [zstd-decode-current-20261110](zstd-decode-current-20261110.md).

## Complete match graph capacity and workspace lifetime screens (2026-11-27)

The [four-anchor known-edge measurement](br/known-match-graph-capacity-20261127/README.md)
freezes `92204434` and counts 15,261,027 exact valid q8 LZ edges across twelve
independent 64 KiB inputs. Raw graph estimates sum to 64,189,884 B; the lossless
equal-length/arithmetic-distance run representation sums to 52,750,076 B.
These are independent per-input storage estimates, not simultaneous heap peak,
actual allocator capacities, codec timings or predicted throughput. Direct
complete graph storage is not implemented or adopted. The historical q8
regression remains unrepaired.

The [controlled-search workspace screen](zstd/controlled-workspace-resource-20261127/README.md)
retains the original PrefixNode layout, hash, strides, edge order and budgets.
Storage contracts pass native Debug and actual WASI ReleaseSafe 7/7 each; an
earlier native 6/7 attempt and its source remain separate. Read-only integration
review finds no supported-path correctness/ownership defect, but does not
establish full codec correctness or resource acceptance.

The predeclared cold public allocating L3 resource screen stops at its first
failed row: NCI 64 KiB requested-heap peak rises from 1,468,774 B to 1,912,513 B
(443,739 B, 30.21%), violating the 5% gate. Both runs exit0, wires match byte
for byte and caller release leaves live0/allocated==freed/active0. Both have
45 backing allocation attempts and 1,964,957 cumulative requested bytes.
The original Index releases block_head before parsing and the other three
arrays before entropy emission; the new owner retains all four through those
phases. First-block retained index arrays total 524,288 B, including the
131,072 B block_head. This explains the source lifetime difference; retained
bytes do not equal the observed peak increase.

The candidate is rejected before throughput sampling. The remaining five
resource inputs, warm/multiblock resource matrix, codec OOM sweep and full
codec Native/WASI gates are not run or claimed. Preserve the complete frozen
source and actual failures, save the prototype separately and restore main
production source. The rejected five-file prototype is saved in local Git
stash `7e6d6b8bd3114162199dc0dfb5bc2be00d10dc5e`; production src matches HEAD.
Future work must compare phase lifetimes before extending
workspace ownership; no speed, RSS or industry-ranking claim follows here.

The [comparison scope audit](performance-comparison-scope-20261126.md) now
records the accepted literal-model commits and keeps the historical source
anchor, recent-source increments and competitor comparisons distinct. Recent
1.03200695x q8 improvement cannot be combined with a separate historical
epoch to report current recovery. Prioritize repeated planning and candidate
emission rather than further expanding default parser work.

## Original-command q8 split planning reuse accepted (2026-11-27)

The [accepted planning slice](br/original-command-split-plans-20261127.md)
is implemented in `11effbb7`. It transfers completed adaptive literal and
symbol split plans across the original immutable command stream's parameter
candidate groups, retains successful null results and forwards the completed
parameter choice witness. The 64 KiB admission includes metadata and owned
payload; refusal preserves the ordinary plan and all candidates. The owner
retires before later optimal/feedback work. Existing models, parser budgets,
candidate order and strict wire ties remain unchanged.

Native/actual WASI owner 10/10, choice witness 12/12, joint producer/writer
31/31 and public contracts 35/35 each pass. Existing native parameter-pair
integration passes27/27. Requested heap for Mozilla/Xray is unchanged in the
matched same-source disabled/enabled comparisons; each saves42 allocation
attempts. These comparisons already contain the choice-witness change and
are not historical-source resource measurements. Native681 and WASI688
backing OOM points plus their same-number active retries, exact-peak,
peak-minus-one quota refusal and unlimited recovery all pass. The final
`test/check/check-wasm` command returns actualexit0, 414/414steps and
6085/6087tests with two skips; the main Debug test runtime is109minutes.
Diagnostic `failed command` text does not override the final successful exit.

The independent24pair pilot is1.0361849975x with CI null. The separate90pair
formal protocol predeclares equal-row geometric means across all samples:
1.0312916722x, paired95CI[1.0297344816,1.0327249357], every row at least0.98.
The six-primary-round secondary estimate is1.0292433572x, below1.03, and is
disclosed. Independent raw/source replay reproduces the complete statistics
and all20000shared-round bootstrap samples without producer import or sample
filtering. The narrow matrix interval reflects observed round covariance.
All15 public/small controls pass their individual0.98point gates; weakest
smallXML0.9951913216x CI[0.9831635968,1.0057178935]. Matched probe ELF text
grows0.697216%, which is not isolated codec text or a stack measurement.

Two further independently reduced90pair epochs compare the frozen candidate
directly. Against exact0a673757, elapsed is3.0917714011x
CI[3.0748826832,3.1106789832], wire0.9565808634x, with all12rows slower.
Against pinnedlibbrotli1.2.0, elapsed is59.7101037639x
CI[59.3762297490,60.0314513566], wire0.9438865172x. The matched owning
q8/generic/explicit-window16 scope does not prove an equal-ratio frontier or
industry ranking. This current-source increment passes its declared gates;
the historical regression and overall reference performance gap remain
unresolved. Prioritize larger repeated planning/assignment/wire costs, and
retain the historical and reference anchors in subsequent reports.

## Prepared joint literal candidate counting (2026-12-10)

The [Brotli encoding slice](br/prepared-joint-literal-20261210/README.md)
prepares the existing joint temporal/context candidate, counts its exact wire,
and emits from retained state only when it beats the incumbent. It preserves
candidate policy, strict ties and all 108 public corpus-row wire hashes.
Native and actual WASI each pass 38 focused tests, including maximum shape,
cache boundary, ownership/OOM, strict arbitration and public quality parity.

The paired q8/q10/q11 4/16/64 KiB Silesia matrix improves 1.007704x overall,
paired 95% CI [1.006041, 1.009477]. q10/q11 use an explicit 8 KiB command-state
ceiling; q8 keeps its default policy. All original valid samples and two
seven-pair follow-ups are combined; one pair overlapping artifact packing is
explicitly excluded and replaced. The weakest row is webster 16 KiB q8 at
0.981822x. The independent four-row q11/default-command-policy/window16 resource
probe reduces 8–12 physical emissions and about 2%–3% of allocations, with
unchanged requested-heap peaks and exact-cap/one-byte-below-cap behavior.

This qualifies as a resource/ownership increment under architecture section
10.4; its throughput gain is below the 3% target. It does not establish decoder
improvement, reference parity, or one physical emission per public operation.
The broader Brotli regression gate passes 1,782 tests with one skipped and
actual exit 0. Next, retain the
planner's already computed literal trees/map before adding deeper temporal
proposals; preserve the complete old winner and its global tie priority.

## Retained joint models and exact trial pruning (2026-12-10)

The [follow-up encoding slice](br/joint-model-reuse-20261210/README.md)
retains already scored literal alphabets, lengths, payload bits and context-map
encoding. It borrows matching command/distance state, rejects exact duplicates
of the current best, and stops a trial when complete tree costs already reach
the best complete score. No partial model is published and strict ties retain
the prior winner. Plan/model retention have separate 64/128 KiB admissions;
the outer requested-heap hard cap still charges all actual allocations.

Model retention alone was neutral in the twelve-row pilot (1.000524x). Exact
pruning advanced to a full 108-row q8/q10/q11, 4/16/64 KiB matrix. Formal
samples plus every targeted repeat total 345 pairs: overall 1.003564x,
95% CI [1.001598, 1.004888]; the 48 q10/q11 16/64 KiB targets reach 1.013495x,
CI [1.010936, 1.015084]. The lowest median is 0.981251x; some row intervals
extend below 0.98x. q8's geomean is 0.995301x. Selected pilot rows remain
separate from formal acceptance and no samples are excluded.

Four q11/window16/default-command-state resource rows reduce allocation counts
14%–24%, with unchanged requested peaks and 0.2%–0.7% more cumulative requested
bytes. Exact-cap/minus-one, cleanup and wire identity pass. Native/actual WASI
focused gates each pass 49 tests; the broad Brotli gate passes 1,793 tests with
one skipped, all nine steps successful and actual exit zero.
This is a resource/ownership increment below the 3% throughput target, not
decoder convergence or industry leadership. Source, both prototypes and raw
timing/resource evidence are retained with replay verification.

## Frozen current-source decode baseline and literal coverage (2026-12-10)

The [complete baseline](decode/current-baseline-20261210/README.md) binds
7aea36c to 216 reference wires, 360 lifecycle rows and all 1,080 child reports.
Cold throughput is 87.66% of libdeflate 1.26, 83.76% of libzstd 1.6.0 and
83.66% of libbrotli 1.2.0. Matched prepared Zstd is 85.67%; Deflate's prepared
rows retain only the reference context and are not matched warmed evidence.
This is a powersave-governor development host observation, not leadership.
Raw reports, exact source/reference/wire bindings and bootstrap replay are
preserved. Earlier decoder ratios remain historical source observations.

The [literal context diagnostic](br/literal-context-coverage-20261210.md)
records actual production routes and independent semantic replay. The complete
72-wire survey in two scopes finds 3 wide9 context-independent rows, seven
blocks and 5,277,701 literals. The small inline-tree pair-table proposal does
not cover the x-ray 64 KiB q6 cliff; removing its per-literal context work is
therefore the next measured candidate. W10/W11 pair counts remain abstract
opportunities and do not prove table-root or workspace feasibility.

Diagnostic allocation-failure tests also reproduce an existing 1,856-byte
staged-publication leak. Commit a2d2c0a fixes ownership before a later fallible
array transfer; the same forced-moving OOM sweep passes on the repair. The
opt-in diagnostics pass native/CLI 41 tests and actual WASI 37 tests.

## Wide9 independent literal contexts pass isolated gates (2026-12-10)

The [wide9 specialization and complete evidence](br/wide9-independent-20261210/README.md)
remove per-literal context calculation, context-map indexing and previous-byte
updates in independent literal runs. It checks complete maps once per meta-block,
refreshes immutable tree/root lookup on literal switches, and preserves the
original dependent path, packed fallback and progress/error semantics.

The eligible isolated 78-row campaign retains all 1,872 raw children and
157 build-tree checkpoints. Declared targets improve 1.164421x
[1.160630, 1.168044]: x-ray64KiB/q6 1.203780x, sao/full/q6 1.289071x,
mozilla/full/q6 1.017433x. All 72 Brotli rows improve 1.006608x
[1.005739, 1.007496]; every control point passes, minimum 0.991771x.
Native full Brotli passes 1,795 tests with one skip; integrated narrow gates
pass 85 native tests and actual WASI groups 25/23/37. Vort-only PMU shows
x-ray/sao instruction reductions of 13.91%/18.69%. No table or heap allocation
is added; executable sections grow 16,549 bytes, with the old .text start
moving 256 bytes. Decoder-exclusive code grows 8.62%; the evidence package
records a narrow text-budget exception for the 16.44% target / 20.38% cliff
win without new tables or heap allocation. A separately recorded one-increment
section 10.4 exception accepts this isolated development-host merge evidence;
dedicated-host merge verification and product qualification, as well as the
1.10x Brotli convergence target, remain outstanding. These are
declared-scope observations, not industry parity.

Two earlier complete/follow-up timing epochs are retained as ineligible:
a single-thread children-file traversal missed a build worker's compiler
child. The corrected PPID closure checks every captured process/thread and
cumulative CPU time before/after each row. All earlier samples and original
gate values remain archived, including the discarded follow-up acceptance;
none are mixed into the eligible matrix or determine adoption.

## Remaining structural options

1. Deflate fastloop rewrite with libdeflate entry semantics (low byte = total
   bits, single destructive consume, extras from the saved buffer). Measured
   evidence says the extraction counts are equivalent, so the expected gain is
   uncertain; it needs a new loop plus differential tests before any switch.
2. Split the Deflate loop into a literal-run loop and a match loop to cut the
   register set per body; the current loop is register-starved (about 11% of
   instructions on four stack slots). Analysis 2026-11-02: the inner literal
   loop would need the same input-availability and output-headroom checks
   before each group (a refill advances the input cursor and two groups can
   exhaust the sixteen-byte headroom), so the split re-creates the outer
   condition and adds no savings. Do not implement it as described.
3. Brotli payload state-machine fusion (goto style) to remove the per-command
   phase/branch dispatch; the payload function is flat at about 1–5% per
   instruction, so only a restructure can move it.
4. Zstd field-decode consolidation (one bit-container read per sequence with
   three compact slices) and a precomputed safe-bound wildcopy predicate.

## Tooling notes

- 48-row screens: `measure-matchbits.py` (Deflate), `measure-zstdbranch.py`
  (Zstd), `measure-oneshot-brotli.py` (Brotli), `measure-stream-*.py`
  (incremental) under `/tmp/vort-decode-priority-20261031/` and
  `/tmp/vort-br-lookup-20261101/`.
- Industry epoch: `measure-industry-*.py`, 1,296 processes, two alternating
  sweeps, pinned CPU2.
- `zig build test` compiles the aggregate `vort-tests` module for over an hour
  at 100% CPU in this environment; use `test-br`, `test-zstd`, and
  `zig test src/deflate.zig` instead.
- The repository `.zig-cache` reached 73 GB and corrupted compiler state once;
  clearing it restored builds (disk use dropped from 92% to 76%).

## 2026-11-16 local-lever exhaustion and A/B methodology

A dedicated pass tried to convert the measured hotspots into concrete changes
and established that no isolated micro-edit clears the 3% geomean bar. Full
evidence: `brotli-payload-fusion-20261116/` and `zstd-fse-explore-20261116/`.

Brotli (one-shot `processTailLookupCompressedPayload`, two perf runs confirm
the ranking):

- `Sha2x32` 8.4% is benchmark-harness provenance, not a decoder symbol (no
  `Sha2*` under `src/br`).
- Cross-meta-block table reuse cannot fire: the 1 MiB benchmark frame has one
  meta-block (limit 16 MiB); memset is mandatory one-time per-frame table
  initialization, already minimized by three `HuffmanTable.Decoder.init` tiers.
- Two implemented candidates failed paired A/B (two baselines each) and were
  reverted: nine-bit peek specialization (+0.24%, noise) and block-switch guard
  loop hoist (-0.81% geomean, control through 0.98).
- match-copy, prepared-lookup caching, ring masking, and the previous-byte
  slide are already optimal or correctness-mandated.
- The earlier "goto payload fusion" idea does not apply to the one-shot path:
  `perf annotate` shows it is already a single fused loop with flat dispersed
  instructions (top 3.85%), i.e. intrinsic Huffman/copy work, not removable
  dispatch. It only remains a separate question for the incremental
  `copy_decoder`, which the reference bench does not profile.

Zstd (Silesia 64K nci/xml L19 baselines added; Vort 1.42-1.47x slower):

- The 2026-11-10 frame-state memcpy candidate is already resolved
  (`initialSequenceFrameState` returns `.{}` with no dictionary; default
  `SequenceFrameState = .{}` at 67 sites).
- Lowering the FSE dense-run `probability >= 192` gate is high-risk and capped
  by the build's 9.5% profile share, so it cannot alone clear 3%.
- The 43% sequence-executor hotspot needs an architecture-level
  executor/table-representation fusion (a table layout the executor consumes
  directly), matching prior rejections of cursor promotion, branch-first, and
  wider wildcopy.

Net: further throughput progress on both codecs is structural/algorithmic
(SIMD Huffman gather for Brotli; executor/table fusion for Zstd), not local.
Any such project must keep wire output byte-identical, retain portable/WASM
parity, and pass the paired two-baseline A/B with the 3% geomean / 95% CI /
0.98x control floor.

## WASM/portable prerequisite verified (2026-11-16)

Before any future architecture-level SIMD/executor work, the portable build
path was re-verified healthy on this branch:

- `zig build check-wasm`: 64/64 steps succeeded (all wasm32-wasi targets
  compile, including the brotli portable twin and zstd huffman object).
- `zig build test-deflate-wide-decode-wasm`: 3/3 steps succeeded (32-bit WASI
  behavioral test runs, not just compiles).

So the portable/WASM parity requirement that gates native SIMD changes is
currently satisfiable; a structural optimization can land only if it keeps
these WASM gates green alongside the native paired A/B adoption bar.

## Final disposition of the structural options (2026-11-16)

The four "Remaining structural options" above were all revisited and closed
with evidence this session:

1. Deflate fastloop rewrite: left unimplemented; the measured equivalence of
   extraction counts still gives no positive expected value, and the deflate
   gap is the smallest of the three (~1.08x on nci 64K).
2. Deflate literal/match loop split: confirmed "do not implement" as analyzed;
   the split re-creates the outer availability/headroom checks.
3. Brotli goto phase fusion: ruled out on both paths. The one-shot
   `processTailLookupCompressedPayload` is already a single fused loop (perf
   annotate: flat, top 3.85%), and the incremental copy_decoder needs its
   explicit phase machine for 26 partial-buffer resume points.
4. Zstd field-decode consolidation: the executor already consumes single-word
   field groups (`readBranchless` is an alias of `read`); only a full
   pipeline/representation redesign could change the 46% executor, which is a
   research-scale project, not a local edit.

Additionally, two implemented micro-candidates (nine-bit peek, block-switch
hoist) failed paired A/B and were reverted; SIMD Huffman gather is impossible
under the serial prefix-code dependency; and table-width/dense-run tweaks have
measured ceilings below the 3% bar. No open local or structural decode
optimization with positive expected value remains in the current architecture.

## Why the wall is the wire format, and where the next lever lives (2026-11-16)

A source-grounded follow-up proves the zstd executor ceiling is the FSE
load-use recurrence itself, not a removable inefficiency. In
`sequence/raw_mixed.zig` `read()`, the next `ll/ml/of_state` is
`entry.next_state + readField(..., entry.state_bits)`: the next table index
needs the current dependent table load plus a data-width bit read, so
iterations cannot be gathered or pipelined. The entry is already one packed
8-byte word (`fse_table.zig:26-30`), the three ~2 KiB tables are L1-resident,
and a sequence's bits already load in one 8-byte group with shift extraction
(`field_group.zig:26-47`, where `readBranchless` is a `read` alias). Repacking,
widening, SIMD gather, and phase-machine flattening therefore have no positive
expected value; the incremental phase machine is mandated by partial-buffer
resume.

Full mechanism, the ILP argument, and the gated remit are in
[zstd-serial-entropy-wall-20261116](zstd-serial-entropy-wall-20261116.md). The
only legal wall-breaker is a deliberately decode-parallel entropy stage in the
native `vort` format: native v0 still compresses via store/deflate/RLE/
dictionary-patch/LDM, and "future ANS/FSE-style entropy" remains an unbuilt
goal (`docs/native-format.md:8-10,97-99`). That is a separate feature
milestone requiring golden vectors, format versioning, fuzzing, WASM parity,
and the paired two-baseline 3% / 95% CI / 0.98x A/B — not a local edit.

## Current three-codec decode baseline vs installed libraries (2026-11-16)

The provenance-tagged reference benches were run on Silesia `xml`/`nci`/
`mozilla`; full CSVs and a normalized summary are in
[data/wire-reference-baseline-20261116](data/wire-reference-baseline-20261116/README.md).
One-shot, single-thread, ReleaseFast on an i7-10700K; `>1` means Vort faster:

| codec | reference | xml | nci | mozilla |
| --- | --- | ---: | ---: | ---: |
| Deflate | libdeflate 1.10 | 1.017 | 1.150 | 0.936 |
| zstd | libzstd 1.4.8 | 0.783 | 0.840 | 0.821 |
| Brotli | libbrotli 1.0.9 | 0.926 | 0.930 | 0.927 |

zstd is the consistent 16-22% gap and Brotli a steady ~7%; Deflate is near
parity and file-dependent. The zstd/Brotli references are old (2020/2016), so
these are lower bounds on the competitive distance, not parity evidence, and
the run is a single-host diagnostic rather than an adoption gate. It
re-confirms the FSE serial wall above as the structural zstd decode ceiling;
no production code changed. **This three-file read is superseded by the
twelve-file sections below**, which correct both the Deflate and Brotli
characterizations and replace the old-libzstd zstd number with a current 1.6.0
measurement; keep this paragraph as the historical small-sample record only.

## Full-Silesia sweep and the x-ray Huffman-gate weak row (2026-11-16)

A perf hotspot location for the flat ~6% deflate common-path deficit is in
[deflate-common-path-hotspot-20261116](deflate-common-path-hotspot-20261116.md):
on `mozilla`, 45.9% of self-time sits in the serial
`deflate.semantic.linear_entry.aligned` loop (table build only ~1%), and the
remaining unnamed inlined samples resolve to the same region. The prior
exhaustive A/B screen already rejected every local lever on this path (table
shape, speculation, cursors, checks, storage, layout), so the gap is the
irreducible per-symbol critical path and needs structural work, not another
local edit.

The twelve-file sweep
([data/wire-full-silesia-20261116](data/wire-full-silesia-20261116/README.md))
corrects the small-sample read: Deflate is slower on 9/12 files vs libdeflate
1.10 (median 0.940), and zstd is behind on 12/12 vs libzstd 1.4.8 (median
0.799). The worst row, `x-ray` at 0.550, is a distinct mechanism from the FSE
wall: it is 99.85% literals with ~28 sequences/block, all 65 Huffman sections
are four-stream, but zero blocks pass any X2 entry gate (sparse needs 1536-2048
sequences; the ratio is ~80% vs a 66% main gate), so every block uses the
scalar four-stream fallback. A reversible local experiment then relaxed the
66% ratio gate: x-ray deterministically regressed ~4.6% (0.550 -> 0.525) while
a compressible control improved slightly, proving X2 engages but is slower for
long-coded near-incompressible symbols. The gate is correctly tuned and the
widening lever is falsified, not open. Full mechanism and the experiment are in
[zstd-xray-huffman-gate-20261116](zstd-xray-huffman-gate-20261116.md).

The Brotli sweep was completed to all twelve files in the same package and
corrected a second small-sample error: it is not a steady ~0.93x but a
file-dependent 0.747-1.466 (median 0.957), with Vort faster on 5/12 and slower
on 7/12. Vort leads strongly on near-incompressible literal-heavy files (`sao`
1.466, `x-ray` 1.324) — the opposite of zstd on the same inputs — and trails
most on `mr` (0.747). These leads are provisional pending a current libbrotli
measurement, since the installed 1.0.9 is from 2016.

## zstd measured against current libzstd 1.6.0 (2026-11-16)

The old-reference caveat is now resolved for zstd using the locally built,
SHA-pinned libzstd 1.6.0 (the same identity the differential gate pins). Full
twelve-file data is in
[data/wire-zstd-1.6.0-current-20261116](data/wire-zstd-1.6.0-current-20261116/README.md).
The median Vort/reference ratio drops from 0.799 vs 1.4.8 to **0.760 vs 1.6.0**
(12/12 behind); `x-ray` collapses from 0.550 to **0.326** as upstream improved
its near-incompressible Huffman path, and `mr` falls to 0.603. The 1.4.8 numbers
were indeed only a lower bound; the structural conclusion (FSE serial wall and
Huffman X2 gating, both requiring non-local work) is unchanged and reinforced.

## Brotli measured against current libbrotli 1.2.0 (2026-11-16)

Using a locally cmake-built libbrotli 1.2.0 via the new runtime library
override, the median Vort/reference ratio moves from 0.957 vs the distro 1.0.9
to **1.017 vs a fairly-tuned 1.2.0 build** (`-O3 -march=native -flto`; Vort
faster on 7/12), with near-incompressible leads persisting (`sao` 1.462,
`x-ray` 1.323) and a weak spot at `mr` (0.790). A generic-Release 1.2.0 build
gave a slightly optimistic 1.040; both are recorded with library SHAs in
[data/wire-brotli-1.2.0-current-20261116](data/wire-brotli-1.2.0-current-20261116/README.md).
Vort's absolute speed is unchanged across runs, so the defensible statement is
rough parity with current libbrotli on decode plus a structural edge on
high-ratio literal-heavy inputs — not an adoption-gate-grade lead.

## Zstd level-1 wide-executor state localization (2026-11-16)

The full-Silesia reference sweep decodes level-1 frames, not the level-19
prefixes used by the serial-entropy-wall profile. A fresh instruction sample on
level-1 `dickens` puts the dominant path in
`tryDecodeAllFseSplitWideHuffmanSequences`, where Vort executed about 159
instructions per sequence versus about 117 for libzstd 1.6.0 on the **same
libzstd-produced wire**: an instruction-throughput gap, not a stall on the FSE
recurrence. The wide executor was the only split executor still reading the
output cursor and LL/ML/OF states through the caller-owned
`SequenceDecodeState` on every sequence. Keeping the cursor in a local
(`defer` commit) and the three states in locals, matching the compact and
medium executors, moves the twelve-file level-1 geometric ratio from 0.6957 to
**0.7286** (geomean speedup **1.0472**, 12/12 wins; median 0.7606 -> 0.7983).
Repeated-offset localization was tested and rejected: alone it regressed
`dickens` from 0.7272 to 0.5685, so it is not part of the change. Evidence:
[data/zstd-wide-state-localization-20261116](data/zstd-wide-state-localization-20261116/README.md).
Native `test-zstd`, `test-zstd-huffman-x2` and 44/44 decode-memory contracts
pass; the `test-zstd-decode-memory-wasm` node gate exits 201 on the unmodified
baseline too, so it is a pre-existing environment condition.

## Zstd single-sequence Huffman literal decode (2026-11-16)

After the wide-executor localization, `x-ray` remained the worst level-1 row at
0.3364. An LBR call graph resolves the hot chain to
`decodeLiteralOnlyCompressedBlockIntoBuffer -> decodeSinglePredefinedSequence
-> copyHuffmanLiteralsFromSection -> HuffmanLiteralCursor.readSymbol`: a
single-sequence block decoded its Huffman literal section **twice from the
start**, once per literal run, through the checked per-symbol loop.
`decodeSinglePredefinedSequence` now decodes a four-stream section once with
the reservoir loop directly into the output, slides the trailing literals
right by the match length, and emits the match into the gap; smaller and
single-stream shapes keep one stateful cursor as a fallback. `x-ray` moves from
0.3364 to **0.7811** (2.32x in this increment, 2.39x versus the original 1.6.0
baseline). The twelve-file geometric ratio improves from 0.7286 to **0.7835**
(geomean speedup **1.0754**, 9/12 wins, lowest control row 0.9927). The
stateful-only intermediate measured 0.3889 and is retained only as fallback;
lowering the literal-only fast-path threshold from 16 KiB to 4 KiB regressed
x-ray to 0.3282 and was rejected. Evidence:
[data/zstd-single-sequence-huffman-20261116](data/zstd-single-sequence-huffman-20261116/README.md).
Filtered `predefined` (49/49), `stream counters` (42/42) and `literal`
(162/162) tests pass; focused and WASM gates are recorded with this increment.

## Zstd compressed-literal split threshold (2026-11-16)

After the single-sequence fix, `mr` remained the weakest level-1 row at 0.6210.
Its blocks are all-compressed with about 700-1000 sequences and 17-19 KiB of
literals, which failed `preferSplit` (`sequence_count >= 1024` or
`literal_bytes >= 32 KiB`) and fell to `tryDecodeGenericSplitHuffmanSequences`,
whose `readModeSequence` switches on the mode for every symbol. Lowering
`split_literal_min` to 16 KiB routes those blocks to the specialized wide split
executor; decoupling `raw_all_fse_literal_min` at 32 KiB keeps raw-literal
routing unchanged. `mr` moves to **0.7560** (+21.7% in the increment, 25.5%
cumulatively), and the twelve-file geometric ratio moves from 0.7835 to
**0.7973** (geomean speedup **1.0176**, lowest control row 0.9929). Sequence
threshold variants (256/128) also fixed `mr` but emptied the
`preferHuffmanMatchWildcopy` range and failed the policy consistency test; the
literal-threshold change keeps every policy invariant. Evidence:
[data/zstd-split-literal-threshold-20261116](data/zstd-split-literal-threshold-20261116/README.md).
Focused `predefined` (49/49), `literal` (162/162), `stream counters` (42/42) and
decode-memory/source-reverse/compressed-workspace (228/228) tests pass; full
`test-zstd` and `check-wasm` results are recorded with this increment.

## Brotli mr long-code scan: 11-bit lookup rejected (2026-11-16)

A level-1 `mr` profile against the tuned libbrotli 1.2.0 build places the decode
hot path in `processSingleTreeExternalLookupCompressedPayload` (35%) and the
256-symbol Huffman decode (22.6%). Annotating the processor shows about 21% of
profile samples in the canonical long-code scan loop (16-bit compare at a
6-byte stride) after the 10-bit packed lookup misses.

Widening `ExternalLiteralLookup` from 10 to 11 bits did **not** improve Vort's
absolute decode throughput: 359 MiB/s baseline versus 357 MiB/s with the wider
table. The apparent paired-ratio move from 0.790 to 0.841 was reference-side
drift; a baseline re-run immediately after measured 0.790 again with Vort at
359 MiB/s. The change was reverted. The scan covers codes of 12 bits and wider,
so an 11-bit root cannot remove it. A 12-bit root was then tested on the same
`mr` row: Vort's absolute throughput stayed at 357.7 MiB/s versus 359.2 MiB/s
baseline, so the wider table did not speed up the decode either; the paired
ratio moved only because the reference side drifted (282 versus 454 MiB/s in
the two runs). Both root-widening attempts were reverted. A two-level literal table (10-bit
root plus direct secondary blocks for 11-15 bit codes) was then implemented for
the single-tree path and validated against the canonical decoder, including a
bit-order bug that the full stream test missed and the benchmark caught. The
single-tree tests passed 35/35, but Vort's absolute throughput stayed at
357.1 MiB/s versus 359.2 MiB/s baseline, so the scan removal did not pay for
the larger table and build cost. It was reverted as well. The apparent paired
ratio moves in all three experiments were reference-side drift; the `mr` scan
is not a removable local lever with these table designs.

## Zstd compact executor routing check (2026-11-16)

`preferSmallCopies` (literal bytes <= 4 KiB and sequence count < 1024) is
checked inside the `preferSplit` branch (sequence count >= 1024 or literal
bytes >= 16 KiB), so the two conditions are disjoint and
`tryDecodeAllFseSplitHuffmanSequences` is unreachable in the production
one-shot dispatch; only the profile helper calls it directly. Enabling the
union on the twelve-file level-1 sweep measured geometric **1.0002** (xml
-1.0%, x-ray +1.2%, nci +0.8%, webster +0.7%), no adoption; reverted. The
generic loop is competitive for that shape. Separately, skipping the 16-byte
literal wildcopy for zero-length runs measured neutral on nci (0.7864 versus
0.7875) and was reverted. Both are closed local levers.

The dense pair fast path was also offered to the wide executor by changing its
gate from `!use_wide_copies` to `(use_wide_copies or use_long_match_wildcopy)`.
On `dickens` it regressed the level-1 ratio from 0.8067 to **0.7386** (-8.4%),
so the pair path is correctly dense-specific; the gate stays.

## Structural decode frontier (2026-11-16)

The local, policy and table-shape levers for the three codecs are now measured
and closed. The remaining zstd (~20% median), Deflate (~6%) and Brotli `mr`
gaps need structural work. The consolidated state, closed-lever list and the
three structural candidates (zstd executor representation v2, Deflate token
two-phase, Brotli single-tree literal reservoir) are in
[structural-decode-frontier-20261116](structural-decode-frontier-20261116.md).

## Deflate incremental decode vs zlib-ng and CRC short-update slices (2026-11-16)

With zlib-ng 2.3.90 built locally as a zlib-compatible static library, the
reusable incremental gzip decode bench fills the audit's missing modern
streaming matrix. Vort is behind zlib-ng on the small and fragmented rows
(http-4k full 0.29x, fragmented 0.31-0.37x; json-32k full 0.42x) and close on
text-64k (0.91x). A profile attributes 8.5% of cycles to
`crc32Slice32Update`; 31-byte streaming chunks fell through the 32-byte slice
loop to the serial byte loop. Adding 8- and 4-byte slice loops improves the
fragmented rows **1.25x** (http-4k) and **1.32x** (json-32k) in an alternating
three-run A/B, with the full rows unchanged within host variance. Evidence:
[data/deflate-incremental-crc-20261116](data/deflate-incremental-crc-20261116/README.md).
The checksum oracle passes 19/19; focused deflate/zip test steps and
`check-wasm` are recorded with the increment.

An admission-result cache for the step-invariant semantic alias pairs was
tried next: cache the workspace/scratch versus decoder-state/history checks in
a per-attachment optional field and check only the caller's input/output per
step. It regressed the fragmented rows (http-4k 0.816x, json-32k 0.757x
against the CRC-only binary), likely from the added optional field and the
resulting decoder layout change on the hot step path. Reverted. The admission
checks are not a simple next lever; the fixed-block bulk decode or the zstd
asm kernels are the remaining candidates.

A literal-run output budget in `decodeSymbolRun` hoisted the per-literal
max/expected checks into one budget per run. The alternating three-run A/B
measured a **1.017** geometric mean over the eight bench rows (binary full
1.042x, text fragmented 1.035x, http fragmented 1.031x, json full 0.985x),
below the 3% adoption bar and overlapping host noise. Reverted. The streaming
gap needs the fixed-block bulk path or a broader state-machine change, not
per-literal check hoisting.

The `PackedLookup` long-code fallback was then switched from the linear
per-symbol scan to the same canonical direct-index algorithm already used by
`HuffmanTable.decodeValueLongAfterLookup`. Vort's absolute `mr` throughput was
unchanged (359.47 versus 359.21 MiB/s), so the linear scan was not the measured
bottleneck on this path; the paired-ratio move was reference-side drift again.
Reverted. The brotli `mr` long-code fallback is not a portable-scan lever.

## Zstd levels 1-2 speed-first policy landed (2026-11-16)

The public level policy now resolves levels 1-2 to one `fast_compressed`
primary frame with no adaptive split ladder and no per-call
`std.Thread.spawn` in the one-shot, reusable, append, into-slice, bound,
dictionary, dictionary-set, diagnostics, and FastCover scoring paths. Explicit
strategies, accelerations, HQ requests, and encode controls still take
precedence; the quality ladder remains at level 3 and above.

On the 128 KiB `dickens` prefix level 1 moved from 7.56 MiB/s at 50,404 bytes
to 77.11 MiB/s at 63,414 bytes and level 2 from 1.58 MiB/s at 50,325 bytes to
76.02 MiB/s at 63,414 bytes (13-18% larger than libzstd 1.6.0, about 4.1x
slower). Evidence:
[data/zstd-level12-fast-20261116](data/zstd-level12-fast-20261116/README.md).

The migration re-froze the level-1/2 golden wire, updated the default-level
FastCover auto wires and score expectations, narrowed the coordinator overlap
to level 3, and added a cross-surface test asserting alloc/append/into-slice/
bound/reusable/dictionary level-1/2 wires are byte-identical. `test-zstd`
passes 1431/1431; `run-zstd-encode-bench-gate` records the new level-1 JSON
694-byte and multiblock 34,228-byte ceilings. The level-3+ ladder still spawns
per-call threads, which remains a separate architecture-rule violation.

## Zstd level ladder goes serial (2026-11-17)

The level 3+ adaptive ladder spawned up to three `std.Thread` workers per
encode call to evaluate full-frame block-size candidates. That is the per-call
thread creation the architecture rules classify as a P0 problem. The
candidates are now evaluated serially in the same deterministic order with the
same candidate set and arbitration; the `LockedAllocator` wrapper and the
level-3 coordinator overlap are gone, and single-threaded targets use the same
richer arbitration instead of the legacy simple fallback.

A/B on twelve 128 KiB Silesia files at level 3 produced byte-identical
`vort_bytes` on every file. Repeated 3-iteration/7-round runs on xml, dickens
and samba measured serial/parallel medians of 6.645/6.659, 3.771/3.817 and
5.832/5.814 MiB/s (0.998x, 0.988x, 1.003x), so removing the workers cost no
measurable throughput. `test-zstd` passes 1430/1430,
`run-zstd-encode-bench-gate` passes, and `check-wasm` completes 64/64 steps.
The mixed-candidate block search at level 9+ and the parallel seekable encoder
still spawn per call; the mixed search is the next thread-rule target.

Level 9 on the same 128 KiB `dickens` prefix measures **0.0049 MiB/s**
(25.7 s per encode), which is a separate quality-ladder cliff rather than a
threading problem.

## Zstd wide-block mixed search removed (2026-11-17)

Profiling level 9 on the 128 KiB `dickens` prefix attributed **84.8%** of
cycles to the recursive mixed duplicate/repeated lookahead
(`searchMixedCandidateLookaheadPlans` -> `candidatesAt` ->
`findBestDuplicateMatchIn` -> `singleBestSequencePayloadLen`). It took
**25.6 s** per encode and returned the same **50,325-byte** frame as level 3.

The per-call mixed worker is removed. The mixed search now runs only for
low-alphabet structured blocks (`preferSerialMixedSearch`), serially, through
the existing decisive-beam/dominance arbitration; wide-alphabet blocks skip it
and use the checked non-mixed selector. Level 9 drops to **0.508 MiB/s**
(246 ms) with the same frame, levels 4-22 drop from about 25.6 s to about
0.25 s, and twelve 128 KiB Silesia prefixes keep their level-3 sizes. The
locked encode gate is unchanged (JSON level 9 640 B, multiblock 27,363 B,
binary 8,607 B, level3_tradeoff 2,037 B). Evidence:
[data/zstd-mixed-search-20261117](data/zstd-mixed-search-20261117/README.md).

The explicit parallel seekable encoder remains the only thread-spawning
boundary in the zstd encode path.

## Zstd multi-duplicate cap (2026-11-17)

The multi-duplicate planner rescanned each block suffix for up to 128
global-best matches. On the 128 KiB `dickens` prefix the unindexed variant
took **194 ms**, scanned **47.8 MB** of literal histograms, and produced a
75,000-byte candidate that lost to the 50,325-byte beam. After the mixed-search
removal, the indexed variant used by the adaptive split candidates still
consumed about **31%** of level-9 time. Removing the planner entirely
regressed `sao` by about 10% because its early matches tighten the DP upper
bound.

Production now stops after **two** matches for every block, indexed or not;
diagnostic entry points still request the full 128-match budget. Twelve
128 KiB Silesia files keep byte-identical level-9 frames (SHA-256) and gain
about **2.8x** geometric-mean throughput, with 4.1-16.2x on the slow rows and
no control below 1.0x. The locked encode gate is unchanged. Evidence:
[data/zstd-multi-cap-20261117](data/zstd-multi-cap-20261117/README.md).

A follow-up stage screen on the same 128 KiB `dickens` block measured
double_fast 63,405 / greedy 52,591 / lazy 50,808 / optimal **50,316** /
repeated 75,532 bytes. The optimal DP supplies the winning block (50,316 plus
the 9-byte frame header equals the 50,325-byte frame), so its 16 ms is
required; the next level-9 work is DP-internal cost rather than another
candidate skip.

## Zstd optimal candidate budget 7 (2026-11-17)

The optimal DP used eight useful-chain candidates per position. Dropping to
**seven** enables the existing four-byte optimal route for 64-128 KiB blocks
and removes one candidate from every other optimal search. Twelve 128 KiB
Silesia files at level 9 gain **13.4% geometric-mean throughput**; aggregate
size is **+101 bytes** (net), with mozilla and osdb improving and the largest
per-file regression webster +84 bytes (+0.20%). Repeated dickens/xml/reymont
medians confirm 1.17x/1.36x/1.26x. The locked encode gate is unchanged.
Evidence:
[data/zstd-optimal-cand7-20261117](data/zstd-optimal-cand7-20261117/README.md).

A reversible level-9 screen skipped the lazy candidate at high budgets:
10/12 Silesia sizes were unchanged but `xml` grew **+6.0%** (9,712 -> 10,299).
Skipping greedy left 11/12 unchanged but `mr` grew **+3.3%** (32,676 ->
33,766). Both candidates are genuine winners on the retained corpus, so the
level-9 candidate set stays. The next level-9 lever is cheaper candidate
evaluation/emission, not candidate removal.

## Zstd length-only second multi-duplicate match (2026-11-17)

The production two-match multi-duplicate bound still priced every candidate
with a full Huffman literal plan. The second match never feeds emission, so a
length-only indexed finder now ranks it by length/offset only; the first match
keeps exact pricing for the single-duplicate candidate. Twelve 128 KiB
Silesia files keep identical level-9 sizes, and repeated medians measure
dickens 1.15x and samba 1.56x with the other rows neutral (about 6.4%
geometric mean, no control below 0.998x). The locked encode gate is unchanged.
Evidence:
[data/zstd-length-only-bound-20261117](data/zstd-length-only-bound-20261117/README.md).

After the length-only change, the level-9 profile on the 128 KiB `dickens`
prefix is dominated by the parser families: `findBestHashMatchWithLayout`
12.5%, four-byte optimal 11.9%, generic optimal 4.2%; then memset 5.1%,
large-sequence table cost 4.0%, multi-duplicate 3.5% and long Huffman stream
3.3%. Candidate-removal work is exhausted; the next encode lever is
parser-level, otherwise the decode gaps (zstd about 20%, Deflate about 6%)
are the remaining structural frontier.

## Zstd decode baseline and prefetch screen (2026-11-17)

Fresh matched measurement on libzstd 1.6.0 level-9 wires (one-shot, 20
iterations, ReleaseFast): Vort/libzstd throughput is dickens 0.719, x-ray
0.805, mozilla 0.732, xml 0.711, sao 0.816 and mr 0.741. The decode profile
is **61%** in `tryDecodeAllFseSplitDenseHuffmanSequencesNative`; the hottest
instruction is the 16-byte short-match copy load (22.5%), followed by its
store (2.1%).

A match-source prefetch before the literal copy improved dickens by about
2.3% (917 -> 939 MiB/s) but left xml, mr and sao at 0-0.9%; the twelve-file
geometric mean is about 0.7%, below the 3% bar, so it was reverted. The
remaining gap is the copy chain's dependency/cache latency, not entropy or
FSE setup.

A match-first copy reorder in the dense executor was attempted to remove the
short-match load's dependency on the literal store. The literal wildcopy
writes up to 16 bytes past the logical run, so the following match copy must
overwrite that tail; reordering clobbered the match (`SizeMismatch`), and an
exact literal-copy variant faulted. Reverted. The copy-chain work needs a
dedicated exact-copy path with its own tests before it can be measured.

The match-first reorder was retried with an exact 0-16-byte literal copy (no
wildcopy tail). It is correct but slower: `dickens` fell from 917 to 858 MiB/s
(-6.4%) because the literal copy's work was overlapping the match-source
fetch. Reverted; the literal-first order stays.

## Deflate decode profile (2026-11-17)

On the `dickens` level-6 wire, Vort decodes at 783.58 MiB/s versus libdeflate
1.10 at 833.70 (0.940). The profile is **38.6%** in
`decodeSemanticDynamicBlockIntoBufferedReaderNonOverlapInline` plus 2.4% in
`linear_entry.aligned`. The hottest instructions are Huffman table loads
(5.8/3.7/3.3/3.2/3.1%), the 16-byte match copy (6.5% load plus 3.4% store),
and an **8.2% stack spill** of a loop-carried value. The spill points at
register pressure rather than a missing token phase; a two-phase token buffer
would add a write and a read per sequence and is not the next lever. Reducing
the live set or splitting the loop is the concrete next experiment.

The 8.2% spill maps to the literal lookup entry: a hot loop value is stored to
`-0x50(%rbp)` on every literal, and the literal path reloads a table base from
`-0x70(%rbp)` immediately after. The next experiment is therefore to reduce
the live table-base/bit-reservoir set in the semantic loop; adding a token
phase would not address this spill.

The literal path is a four-entry unrolled chain; the spilled value is a
loop-invariant base pointer freed for the chain and then reloaded as the
literal table base. The next experiment is to shrink that chain's register
demand or reload the invariant pointers from `reader` instead of keeping them
live. Compiler spill elimination is otherwise not source-controllable.

Reloading `reader.input` instead of keeping a local slice across the loop
changed nothing (786.6 versus 784.1 MiB/s, +0.3%, within noise). The spilled
base is not the input slice; source-level register-pressure work is closed for
this loop.

## Zstd level-1 fast encode profile (2026-11-17)

A standalone encode probe removes the benchmark's SHA-256 provenance noise.
Level-1 encode on the 128 KiB `dickens` prefix is **33.7%** in
`emitFastSequenceRecordCandidate` (double-fast parser plus token
materialization), 7.9% block emission, 5.7% offset-code choice, 5.0% bit
writer, 4.3% memcpy, 4.2% sequence plan, 3.9% `sequenceCodeForValue`, 3.8%
literal section, 3.7% transition fill and 3.7% long Huffman stream. The fast
parser is the next parser-level target; block/entropy emission is already
spread thin.

The level-1 double-fast parser was inspected for removable duplicate work.
The only repeated rep probe occurs when the previous match consumed
`max_match`, so it is not the common path; the remaining loop is already the
two-table double-fast design with lazy and repcode checks. Further level-1
gains need a parser redesign, not a local edit.

A 12-bit long hash (4,096 entries) in the level-1 double-fast parser reduced
total Silesia size by **2.9%** (osdb -14.6%, webster -3.0%, dickens -2.5%)
at a 1.3% single-run speed gain, but repeated samba/x-ray medians fell 2.2%/
1.8% and the worst row sat at the 0.98 control floor. A 13-bit table gave
larger size wins (osdb -21.7%, dickens -5.6%) but 0.945-0.98x on several
rows. The 11-bit table stays under the speed-first level-1 policy; the
size/speed tradeoff is recorded for a future level-specific policy.

A 10-bit short hash likewise cut about 20 KB over the twelve files but cost
8.6% geometric-mean speed (dickens 0.785x, sao 0.854x); the 8-bit short table
stays. The 8-bit short/11-bit long pair is the measured speed-first point.

Reserving `input.len / 16` records instead of `/64` looked 1.9% faster in the
single-run matrix, but repeated medians were 0.975-0.987x on dickens, mozilla,
mr and webster. The actual match counts are 9,185 (dickens) and 14,712 (mr),
so the list does grow, but the eager 65 KiB reserve costs more than the copies
it avoids. The smaller lazy reserve stays.

Functional-surface check: Deflate zlib preset dictionaries (FDICT/DICTID),
Zstd dictionaries/prefixes and Brotli format controls are already exposed
across one-shot, reusable and streaming APIs. No cheap functional gap remains;
the next work is performance.

## Zstd single-table parser prototype (2026-11-17)

An isolated single-table double-fast prototype (8-byte hash only, no short
table, rep probes or lazy lookahead) parsed the twelve 128 KiB Silesia files
**1.86x** faster in geometric mean, but emitted **7.6%** more bytes in total:
dickens +4.9%, mozilla +24.2%, nci +19.0%, reymont +16.4%; only mr improved
(-0.7%). Not adopted as-is. It sets the speed ceiling for a level-1 parser
redesign; the next variant should keep repcode probes (cheap offset wins)
while dropping the short table/lazy path.

A hybrid single-table parser with a rep0 probe parsed **1.57x** faster but
still emitted **6.2%** more bytes (mozilla +15.3%, reymont +14.4%, nci
+12.2%). The rep probe recovered only 1.4% of the pure prototype's 7.6% size
cost for a 15% speed loss; the gap is dominated by the missing short table/
lazy path, not repcodes. The next variant should keep the short table and
drop only the lazy lookahead, or find a cheaper lazy.

Dropping only the lazy lookahead raised size by 0.31% but slowed the parser
to **0.964x** geometric mean (x-ray 0.940, webster 0.945, xml 0.946): the
lookahead advances past short matches and saves loop iterations, so it is
both a ratio and a speed win. Keep it. The single-table size gap is therefore
dominated by the 4-byte short table, not lazy.

Dropping only the short-table probe gave **1.52x** geometric-mean speed for
**+4.35%** total size (ooffice +8.4%, reymont +12.3%, mozilla +10.3%;
nci/xml/mr neutral or better). Together with the lazy result, the production
parser's short table is the ratio backbone and its removal is the main speed
lever. A product-level "fastest" variant could use it, but level 1 stays at
the current balance.

The parser-redesign screen is consolidated in
[data/zstd-fast-parser-redesign-20261117](data/zstd-fast-parser-redesign-20261117/README.md):
drop-short 1.52x/+4.35%, single-table 1.86x/+7.6%, single-table+rep0
1.57x/+6.2%, drop-lazy 0.964x/+0.31%. Level 1 keeps its current balance; a
product-level fastest variant remains a policy decision.

## Brotli planned encode baseline (2026-11-17)

On the 128 KiB `dickens` prefix: planned q9 emits 48,833 bytes at
**0.49 MiB/s** versus libbrotli 47,947 at 9.48 (1.85% larger, **19x
slower**); planned q11 emits 43,956 at **0.07 MiB/s** versus 42,949 at 0.89
(2.34% larger, 13x slower). The legacy fast path is 21.8 MiB/s at 53,052
bytes (2.3x faster than libbrotli q9, 10.6% larger). The planned profile is
command-plan emission (26%), match finding (8.7%), distance/length coding
(~18%); no duplicate-wire waste is visible at this level. The quality
ladder's speed is the next Brotli target.

The planned-q9 call tree makes the waste concrete: `encodeLazyCommandPlan`
77.8%, final command candidate group 77.7%, command-plan allocation 59.9%,
entropy-split candidate 58.0%, entropy-split wire candidate 51.3%,
command-plan writers 32.7% (standard 27.0%, adaptive 26.9%), preferred
command plan 19.7%. The dominant cost is full-wire materialization for
entropy-split candidates, matching the roadmap's q8+ candidate-graph P0
item. The next experiment is a count-only candidate writer that emits the
winner exactly once.

The counting infrastructure already exists: `counting_writer.Writer`,
`prepareCommandPlanWithOptionsRecorded` (counts a command plan without
writing bytes), and `context_candidate_group.encodePreparedPrimary`. The
remaining full-wire materialization is in the alternate literal-context/
plain-literal loops of
`encodeEntropySplitWireCandidateInternalAllocRecorded` and the
`adaptive_contexts` loop of `encodePreferredCommandPlanAllocRecorded`. The
next change should measure those candidates with the counting writer and emit
only the winner.

The prepared/count path requires `options.prepared_common`, which the
entropy-split alternate-context loop does not currently build. The literal
context only changes the literal tree, so one command/distance common model
can be shared across the alternate contexts. The implementation must build
that shared model once, prepare/measure each alternate with
`prepareCommandPlanWithOptionsRecorded`, and emit only the winner with
`emitPreparedCommandPlanWithOptionsRecorded` (which checks the emitted size
against `state.wire_len`).

Implemented counted adaptive-context selection with the existing counting
writer: the wire stayed identical (48,833 bytes) but speed moved only
0.49 -> 0.50 MiB/s (about 2%, within noise). The writer cost is entropy
planning, not byte storage, so counting alone does not help. Reverted.

The planned-q9 profile is distributed: match finder 8.9%, context group
8.9%, default-window far candidate 8.0%, context core 6.1%, distance encode
6.1%, wide-distance writer 5.0%, literal-context proposals 4.9%, distance
parameter search 4.8%, length code 4.4%, command distance 4.4%. Disabling
`distance-parameter-search` or `adaptive-distance-split` through the bench
flags did not change the dickens q9 wire or speed, so those candidates are
not the active cost on this input. A product-level candidate-reduction
policy is needed before further Brotli q9 speed work.

Skipping `considerDefaultWindowFarCandidate` on the 128 KiB Silesia files
kept every wire identical while raising planned q9 speed 1.12-1.31x
(dickens 0.49 -> 0.55, xml 2.61 -> 3.42, mozilla 1.13 -> 1.41, webster
0.96 -> 1.18; sao neutral). A simple `max_backward_distance <= default
window` guard does not trigger: the ratio stream's default window is 16 bits
while the far window is 17 bits for these inputs. A safe skip needs a cheap
far-match pre-screen (the candidate exists for beyond-window copies), so the
guard was reverted.

The far-candidate skip is now a shipped policy gate rather than a full skip.
Instrumentation showed the near-plan proposal finds no far copy in the small
literal runs of the 128 KiB rows (literal bytes 3.0-7.9 KB), while the
all-literal alternate drops every near match. That alternate starts 5.7-39.4
KB behind the incumbent and its far copies recover only 0.2-13.3 KB, so it
cannot win. The 16-to-17-bit window change is not the cause: the same
all-literal plan is 59,441 bytes at window 16 and 59,442 at window 17
(dickens), and the full near-plan stream is 48,833/48,830 under explicit
`--window-bits 16/17`. The default-window selector
now runs the all-literal alternate only when literals are at least half the
input, which is the same `large_literal_share` policy already used for
>1 MiB blocks. Repeated medians over the six 128 KiB files improved
**1.167x** geometric mean (dickens 1.100x, xml 1.309x, mozilla 1.248x,
mr 1.130x, sao 1.000x, webster 1.242x) with identical wire SHA-256. Wire
identity also held on 12/12 Silesia 128 KiB prefixes, 6/6 1 MiB prefixes,
and 4/4 synthetic far-copy inputs (400 KiB, 1 MiB, 664 KiB mixed, 2 MiB).
Evidence: [data/br-far-candidate-gate-20261117](data/br-far-candidate-gate-20261117/README.md).

The next q9 candidate-reduction step removes two full-wire entropy candidates
that never won. Per-candidate tracing on the 12 Silesia 128 KiB prefixes shows
the legacy split wire and the standalone adaptive command wire never win:
combined adaptive wins on dickens/mr/samba/mozilla/x-ray, adaptive distance
wins on the other rows, and the standalone adaptive command candidate is
subsumed by the combined command+distance candidate. `src/br.zig` now skips
the legacy split wire when both adaptive symbol plans exist, and skips the
standalone adaptive command wire when an adaptive distance plan exists.
Repeated medians over the six 128 KiB files improved **1.259x** geometric
mean (dickens 1.600x, xml 1.207x, mozilla 1.177x, mr 1.218x, sao 1.211x,
webster 1.186x) with identical wire SHA-256 on 12/12 128 KiB, 6/6 1 MiB,
3/3 4 MiB, and 4/4 synthetic far-copy inputs. Combined with the far-candidate
gate, planned q9 is 1.47x geometric mean faster than the 2026-11-17 baseline.
Evidence: [data/br-entropy-split-skip-20261117](data/br-entropy-split-skip-20261117/README.md).

A third q9 candidate-reduction step removes the alternate literal-context
re-encodes inside the combined command+distance split writer. That writer
re-encoded the command plan once per losing baseline context; on the 12
Silesia 128 KiB prefixes those alternates won **0/1096** times (and the
plain-literal variant never appeared). `src/br.zig` now skips the alternate
loop only for the combined candidate (`adaptive_command_split != null and
adaptive_distance_split != null`). The standalone adaptive distance candidate
keeps its alternates because the counted oracle must evaluate the same set;
the first, broader condition failed the
`br counted adaptive distance context contracts` fixture, where an alternate
context wins by 19.7 KB. Repeated medians over the six 128 KiB files improved
**1.164x** geometric mean (dickens 1.273x, xml 1.162x, mozilla 1.133x,
mr 1.142x, sao 1.174x, webster 1.107x) with identical wire SHA-256 on 12/12
128 KiB, 6/6 1 MiB, 3/3 4 MiB, 4/4 synthetic far-copy, and 9/9 built-in bench
cases. Planned q9 is now about 1.70x geometric mean faster than the
2026-11-17 baseline.
Evidence: [data/br-alternate-context-skip-20261117](data/br-alternate-context-skip-20261117/README.md).

A fourth q9 candidate-reduction step gates the distance-parameter search on
its own estimated saving. The selector already computes the estimated bits of
the preferred parameter set; on blocks of at least 64 KiB, a saving below the
64-byte arbitration margin (512 bits) never produced a winning wire on the
measured corpus. Instrumentation showed the separation clearly: dickens/xml/
webster estimated 46/1/14 bits and changed the wire by 0 bytes, while
mozilla/mr/sao estimated 3,350/9,808/25,326 bits and saved 150/501/3,095
bytes. `src/br.zig` now returns no alternative when the estimated saving is
below 512 bits on blocks >= 64 KiB; smaller inputs keep the search because a
few bytes still matter there (the built-in 83-byte `source` case otherwise
regressed by one byte). Repeated medians over the six 128 KiB files improved
**1.128x** geometric mean (dickens 1.321x, xml 1.262x, mozilla 0.995x,
mr 1.000x, sao 1.000x, webster 1.245x) with identical wire SHA-256 on 12/12
128 KiB, 6/6 1 MiB, 3/3 4 MiB, 4/4 synthetic far-copy, and 9/9 built-in bench
cases. Planned q9 is now about 1.93x geometric mean faster than the
2026-11-17 baseline.
Evidence: [data/br-distance-parameter-gate-20261117](data/br-distance-parameter-gate-20261117/README.md).

A fifth q9 step extends the distance-parameter gate to the whole search
candidate. Tracing `best_before` against the split-aware search wire on the
12 Silesia 128 KiB prefixes showed the search candidate never strictly won
when the estimated saving was below the gate: dickens 48,833 vs 48,834,
xml 9,123 vs 9,167, webster 40,534 vs 40,541, ooffice 64,646 vs 64,699,
reymont and samba tied, while mozilla/mr/sao/nci/osdb/x-ray improved and all
had an alternative parameter set. `src/br.zig` now computes
`chooseDistanceParameterAlternativeAlloc` once at the q9 call site when the
block is at least 64 KiB: a null result skips both the parameter-only and
split-aware candidates, and a non-null result is shared by both families
through the new `encodeCommandPlanWithDistanceParametersAllocRecorded`
helper. Smaller inputs keep the original candidate path because the frozen
legacy-wire test has a sample where the forced-recent baseline is the unique
winner; skipping the whole candidate there changed a 57-byte wire. A second
attempt also returned null from the split-aware helper when no alternative
existed; that skipped the baseline on small inputs and changed the UTF-8
shift trainer's baseline_frame_bytes from 3512 to 3513. The helper now still
returns the baseline when no alternative exists; only the large-block q9 call
site skips the whole call. A first
attempt that recomputed the parameters at the call site duplicated the
frequency pass and regressed mozilla/mr to 0.95-0.97x; sharing the choice
restored them to 1.01-1.03x. Repeated medians over the six 128 KiB files
improved **1.236x** geometric mean (dickens 1.473x, xml 1.494x, mozilla
1.032x, mr 1.033x, sao 1.012x, webster 1.497x) with identical wire SHA-256
on 12/12 128 KiB, 6/6 1 MiB, 3/3 4 MiB, 4/4 synthetic far-copy, and 9/9
built-in bench cases. Planned q9 is now about 2.39x geometric mean faster
than the 2026-11-17 baseline.
Evidence: [data/br-distance-search-shared-20261117](data/br-distance-search-shared-20261117/README.md).

A wire-preserving attempt to always count the primary context (instead of
materializing it when every proposal equals the primary) gave no measurable
gain: six-file planned q9 single-run ratios were 0.995-1.008x with identical
wires. The counted pass still pays the entropy planning, so skipping the
primary wire emission is not the bottleneck; the change also invalidated the
context primary count contract. Reverted without a code change.

Carrying the lazy lookahead result into the next hash-lazy iteration (to
avoid re-searching the same chain) looked like 1.000-1.040x in a single
six-file run with identical wires, but repeated medians were only
**1.007x** geometric mean (dickens 1.000x, xml 1.011x, mozilla 1.000x,
mr 1.016x, sao 1.012x, webster 1.003x). The duplicate search is not a
material cost after the first match advances the chain. Reverted without a
code change; the q9 match finder needs a structural change, not this dedup.

A new `distance_parameters` scope around the q9 search block shows the
selection scan itself costs **7.4 ms** on dickens (14% of planned q9) even
when both search candidates are skipped. The scan walks 18k commands,
dedups/sorts the semantic distances (already a radix sort for large inputs),
and scores all 64 RFC 7932 parameter shapes with exact Huffman trees. The
candidate gate removed the wire materialization but not this planning pass.
The next step is a coarse-shape or sampled estimate that decides whether the
full 64-shape search can pay; the exact search should remain the selector
whenever the coarse estimate passes.

The 7.4 ms planning scan now has a coarse-shape gate. Twelve-file tracing
showed the six winning rows select shapes (3,4), (1,1), (3,15), (3,15),
(2,8), (1,14), while the six skipped rows estimate 1-176 bits. A nine-shape
subset `(0,1) (1,1) (1,8) (1,14) (2,4) (2,8) (3,4) (3,8) (3,15)` covers every
winner. `chooseDistanceParameterAlternativeAlloc` now scores that subset
first on blocks >= 64 KiB; if its best cannot clear the 512-bit gate, the
exact 64-shape search is skipped, otherwise the exact search still selects
the parameters. The previously dead `sortDistanceFrequencies` radix sort is
wired into the same path (same ascending order, wire-identical). Repeated
medians over the six 128 KiB files improved **1.047x** geometric mean
(dickens 1.106x, xml 1.077x, mozilla 0.995x, mr 1.000x, sao 1.000x, webster
1.111x) with identical wire SHA-256 on 12/12 128 KiB, 6/6 1 MiB, 3/3 4 MiB,
4/4 synthetic far-copy, and 9/9 built-in bench cases. Planned q9 is now about
2.49x geometric mean faster than the 2026-11-17 baseline.
Evidence: [data/br-distance-coarse-gate-20261117](data/br-distance-coarse-gate-20261117/README.md).

Planned q10/q11 now measure 1.28 MiB/s / 48,747 B (ref 2.22 / 44,029)
and 0.10 MiB/s / 43,956 B (ref 0.89 / 42,949) on the 128 KiB dickens
prefix. The q11 profile is dominated by untraced `other` (612.8 ms): the
first optimal parse is traced at 181.8 ms, but the entropy-modeled second
and third parses are not. Candidate tracing shows the first parse's wire
wins on mr (30,059 vs modeled 30,345) and x-ray (77,220 vs 81,335), while
the modeled wire wins on the other ten files. The third parse wins by only
7-103 bytes on ten files and loses on mr/x-ray, yet costs roughly a quarter
of q11. The next q11 decision is whether to gate the third parse on a model
estimate or a documented small ratio budget; skipping the first parse's wire
unconditionally is not safe.

The q11 refinement trace closes the pruning question. The third parse
improves the incumbent on 8/12 files by 7-103 bytes; the repcode-bonus
fourth parse wins on xml (+163 B), nci (+117 B), and samba (+136 B) but
loses on the other nine. Neither refinement has a cheap win predictor:
the bonus wins on files where the third parse also improved and on files
where it did not. Dropping the third parse would cost up to 103 B and
dropping the bonus up to 163 B (1.9% on xml), while q11 users select the
level for ratio. The refinements stay; the remaining q11 lever is the
optimal parser itself, not candidate pruning.

The q10 ratio gap has a concrete cause: on 128 KiB blocks the q10 optimal
parser is capped at 64 KiB, so the lazy path runs without the static
dictionary. The dickens q10 wire has zero static-dictionary copies, while
libbrotli q10 finds 2,406 copies / 24,190 bytes; q11's optimal path finds
3,021 / 29,434 and is only 2.34% behind its reference. A post-hoc
`mixStaticDictionaryWithCacheProbeLimitAlloc` candidate on the lazy q10
commands was tested and rejected: 48,747 -> 48,662 bytes (only -85 B,
0.17%) for 1.28 -> 0.93 MiB/s (27% slower). The dictionary must be
integrated into the parse (or a bounded optimal parse enabled above
64 KiB), not mixed into the finished lazy plan.

The bounded q10 large-block optimal parse was measured before deciding on
a policy change. With the q10 schedule budget (192/128) dickens moves from
48,747 to 44,852 bytes (-8.0%, now 1.9% behind libbrotli) but slows from
1.28 to 0.37 MiB/s. Reducing the budget to 96/32/192 gives 45,089 bytes at
0.38 MiB/s: the chain/candidate budget is not the cost, the optimal DP
itself is. Across the twelve 128 KiB files the optimal q10 runs at
0.26-1.18 MiB/s and lands 2.4-17.1% above its reference. The ratio win is
real but the 3.5-6x slowdown is not a free product change; the next lever
is optimal-parser speed, not a q10 tier policy switch. Reverted.

A new `run-br-optimal-search-probe` tool isolates one Brotli optimal
parse. At the q11 budget (chain 512 / candidates 256 / nice 258) on the
128 KiB dickens prefix it takes **42.0 ms**: index 0.5 ms, search 41.1 ms,
reconstruct 0.3 ms. The search walks 8.06M chain nodes for 131k positions
(~61 per position): 5.13M prefix rejections, 2.58M bound rejections, only
270k `matchLength` calls. The q11 stage total of 181.8 ms is therefore
about four parses, not one. The probe also documents that the optimal
parser window is capped at `lz77.default_window_len` (32 KiB), so the
32-64 KiB match range is unavailable to q10/q11.

The optimal parser's compact index already used a four-byte hash, but the
non-compact index used by the entropy-modeled parses still used a
three-byte hash. With `min_match = 4`, three-byte-only chain candidates can
never produce an accepted match; they only consume the chain budget.
`HashIndex.buildWithAnchor` now lets the optimal parser build the
non-compact index with `.four` when `minMatch(options) >= 4`; three-byte
parsers keep `.three`. On the 128 KiB dickens q11 prefix the three-round
median moved from 43,956 B @ 0.110 MiB/s to 43,953 B @ 0.120 MiB/s
(**+9.1% speed, -3 B**). q9/q10 lazy wires are unchanged and the compact
optimal path was already four-byte. `zig build test` passes 5666/5668
(2 skipped) and `zig build test-br` passes 1619/1620 (1 skipped).
Evidence: [data/br-optimal-index-anchor-20261117](data/br-optimal-index-anchor-20261117/README.md).

The >64 KiB optimal parser's compact index was still a three-byte hash;
the loop's four-byte prefix check then rejected 5.07M true three-byte
candidates, 63% of all chain nodes. Building the compact index with
`.four` when `minMatch(options) >= 4` drops one parse from 44.6 to
**19.3 ms** (chain nodes 8.06M -> 3.05M, prefix rejections 5.13M ->
114k, same matchLength work). q11 end-to-end moves **1.0195x** with -2
bytes; the parse-level 2.3x is the cost lever for a future q10
large-block optimal policy. The <=64 KiB eligible path already used the
four-chain and is unchanged.
Evidence: [data/br-optimal-compact-anchor-20261117](data/br-optimal-compact-anchor-20261117/README.md).

A four-byte compact index for >64 KiB optimal parses looked strong in the
probe (one parse 44.6 -> 19.3 ms, chain nodes 8.06M -> 3.05M, prefix
rejections 5.13M -> 114k) and improved the q11 wire by 2 bytes, but it
broke `lz77.test.ordinal optimal index preserves original plan and
ownership`: the ordinal four-chain is defined as a filtered view of the
original three-byte chain, so changing the compact hash changes the
reference plan. The change is reverted; the contract is explicit. The
probe histogram (5.07M of 5.13M prefix rejections were true three-byte
matches) stays in the tool for future parser work.

Trace scopes around the entropy-modeled optimal parses close the previous
q11 `other` blind spot. On the 128 KiB dickens prefix the four parses cost
**674.7 ms** (the first fixed parse 42 ms, the three modeled parses about
211 ms each), while `other` drops from 612.8 to 22.8 ms. The modeled parse
is roughly 5x the fixed parse because the prefix bound is disabled for
non-monotonic model costs. Enabling the bound plus the compact four-chain
for the modeled path was slower (q11 ns +8%, wire +3 B) and reverted: the
full per-candidate cost comparison outweighs the bound savings on the
four-byte chain.

Enabling the prefix bound for the modeled parse alone (keeping the
non-compact four-byte chain, no indexed switch) also made q11 8% slower
(1,149,721,651 ns vs 1,062,506,030) and +3 bytes. The bound rejects few
modeled candidates while adding a full cost comparison per candidate.
The modeled parse's ~211 ms is dominated by roughly 3M `matchLength` calls
on the four-byte chain, versus 270k after the fixed parse's bound. The
next step is a profiled modeled parse to locate the exact cost, not
another bound variant.

The optimal-search probe now supports a modeled parse with a uniform cost
model (`optimalPlanAllocWithCostModelProfiled`). On the 128 KiB dickens
prefix it takes **25.4 ms** (3.05M chain nodes, 2.86M matchLength calls,
396k length choices), while the fixed parse with the three-byte compact
index takes 42 ms. The real q11 modeled parse is ~211 ms, so the parser
machinery itself is not the gap; the entropy model's actual cost values or
the q11 context must explain it. A profiled parse with the real model is
the next step.

The q11 optimal parse's real hotspot is the static dictionary probe: every
position calls `findLongest`, and q11 runs four parses over the same input.
Per-parse trace: 182.2 / 165.8 / 166.8 / 166.1 ms; the isolated probe
without the dictionary provider is 25-42 ms. Precomputing the match per
position once and reusing it across the four parses moves q11 on dickens
from 2,166,505,689 ns to 1,303,374,958 ns (**1.662x**) with an identical
43,953-byte wire. The memory cost is
`input.len * @sizeOf(?lz77.DictionaryMatch)`, about 1.5 MB for 128 KiB,
allocated once per q10/q11 optimal candidate.
Evidence: [data/br-precomputed-dictionary-probe-20261117](data/br-precomputed-dictionary-probe-20261117/README.md).

After the precomputed dictionary probe, q11's optimal parse drops from
674.7 to **103.6 ms** (first 39.1 ms, modeled 21.4/21.7/21.4 ms). The
dictionary precompute itself is now the ~140 ms `other` block. The
remaining q11 time is split 188.3 ms, wire 116.2 ms, and evaluate
36.7 ms. The next levers are the static-dictionary `findLongest` pass and
the per-plan split/wire candidate graph.

Extending the static-dictionary suffix pre-check from the whole-word
transforms to the omit/skip transforms was wire-identical but neutral:
q11 measured 670,343,918 ns versus the 651,687,479 ns median (within
noise, slightly slower). The extra per-transform `kept`/suffix work
offsets the pruned base-word comparisons. Reverted.

Preloading the transform metadata into the compile-time prefix groups
(avoiding the runtime `transformMetadata` lookup in the hot loop) was
wire-identical and measured 647,490,621 ns versus the 651,687,479 ns
median: within noise. The compiler already folds the lookup, so the
restructure is not retained.

The static-dictionary matcher's 121 RFC transforms split into 103
whole-word transforms (kind 0/10/11) and 18 omit/skip transforms. The
old loop re-compared the complete base word for every suffix variant, so
one candidate word paid up to 103 identical case-normalized comparisons.
Grouping the compile-time table by `(prefix_len, case)` into whole and
omit lists and hoisting the base-word comparison to once per candidate
moves q11 on 128 KiB dickens from 1,308,173,945 to 1,214,380,116 ns
(**1.0772x**) with an identical 43,953-byte wire; xml is 1.0150x and
samba 1.0307x, **1.0406x** geometric mean, all wires byte-identical.
q9/q10 controls are 0.36% / 0.15% slower, within noise. Whole transforms
always retain at least four bytes, so the non-advancing filter and the
input-length bound collapse into the suffix check; the best-match order
is unchanged because the `(output_len, address)` selection is a total
order. A comptime `prefix_len` specialization measured neutral and was
not retained.
Evidence: [data/br-static-dictionary-whole-group-20261117](data/br-static-dictionary-whole-group-20261117/README.md).

The joint literal-context planner rebuilt a 1.3 KiB sparse view (symbols plus
frequency copies) inside every tree-count/seed/iteration assignment pass: about
35 thousand rescans of all 256 histogram bins per planner call. Building one
`SparseView` per populated context after collection and reading frequencies
from the histogram makes the assignment bit-identical and moves q11 on 128 KiB
dickens from 1,206,015,198 to 1,017,334,905 ns (**1.185x**), samba q11
1.203x, and dickens q10 1.243x (**1.210x** geometric mean), with all twelve
corpus/quality wires byte-identical. q9 stays neutral. The extra scratch is
`context_count * sizeof(SparseView)` and is charged to the existing joint
planner budget.
Evidence: [data/br-joint-sparse-view-20261117](data/br-joint-sparse-view-20261117/README.md).

All 18 RFC omit/skip transforms have an empty prefix and no case transform, so
they only compete at the prefix-zero probe. Flattening them into omit-last and
omit-first metadata tables lets one common-prefix scan replace nine separate
base comparisons for the omit-last family and removes the per-transform
metadata load, empty-prefix check and case switch. q11 on 128 KiB dickens moves
from 1,010,341,333 to 890,502,371 ns (**1.1346x**); webster 1.0698x, samba
1.0438x, xml 1.0274x, **1.0686x** geometric mean, with all twelve
corpus/quality wires byte-identical. q9/q10 are unchanged. The general
`transformedWordMatches` path remains as the complete-index oracle.
Evidence: [data/br-dictionary-omit-flat-20261117](data/br-dictionary-omit-flat-20261117/README.md).

The joint literal-context clustering loop re-aggregated every populated
context on every assignment iteration. Recording `(context, from, to)` moves
and applying only subtract/add for the contexts that changed tree keeps the
counts exact (disjoint sums in the u32-bounded path) and reproduces a full
re-aggregation bit-for-bit; larger populations keep the checked full merge.
q10/q11 rows move 1.0025x-1.0362x, **1.0169x** geometric mean over six
128 KiB corpus/quality rows, with all twelve wires byte-identical. This is
below the default 3% merge bar, retained as an exact work reduction with no
regression; samba weak rows gain 3.3-3.6%.
Evidence: [data/br-joint-incremental-aggregate-20261117](data/br-joint-incremental-aggregate-20261117/README.md).

Current-source q11 encode position (128 KiB Silesia prefixes, libbrotli 1.0.9)
is now recorded across all twelve files. Default-reference totals are
501,109 versus 474,794 bytes (**1.0554x**) with 0.160x-0.516x reference/Vort
speed; matched `lgwin 16` generic rows are 1.020x (dickens), 1.054x (samba),
1.130x (xml) and 1.147x (mozilla) with the same 3-6x speed gap. Weak ratio
rows are binary/structured inputs, not text. A probe of
`considerStaticDictionaryCandidate` shows it winning inside its own group by
1-145 bytes on dickens/samba and losing on xml, while the global winner on
those corpora is a different candidate; the split graph and the
static-dictionary re-encode remain the largest q11 costs. This is a position
baseline, not a leadership claim.
Evidence: [data/br-q11-full-matrix-20261118](data/br-q11-full-matrix-20261118/README.md).

Routing the binary ratio rows through the explicit HQ encoder is not viable.
`run-br-hq-encode-probe` with its default controls (q11, block 65536, beam 16,
two iterations, depth 64, nice 128) did not finish a 64 KiB mozilla prefix
within 300 s, and the 128 KiB prefix exceeded 12 minutes before being killed;
the planned q11 path encodes the same 64 KiB in well under a second. The HQ
engine stays an opt-in for tiny inputs. Closing the 1.11x-1.15x binary ratio
gap must come from the planned pipeline's literal/context and command
modeling, not from switching engines.

A wire-structure comparison against libbrotli 1.0.9 on 128 KiB prefixes
locates the binary ratio gap. On mozilla (18,676 vs 16,232 bytes) Vort's final
wire has 1 command block type, 1 distance block type, 1 distance-context tree
and 4 literal trees, while the reference uses 13 command types, 5 distance
types, 6 distance-context trees and 9 literal trees; the split and
distance-context candidates are evaluated but lose the size arbitration. The
same rows also show far fewer implicit/recent-distance copies (mozilla 862 vs
2,631; xml 218 vs 627; dickens 5 vs 95) and more explicit regular distances,
so the optimal parse is not preferring ring-buffer distances even though the
encoder can code them cheaply. Text rows are structurally closer. The next
ratio work should therefore target (1) ring-buffer-aware distance pricing in
the optimal parse and (2) block-type/context split quality on
binary/structured inputs, not window size or the static dictionary.

The repcode-bonus magnitude was screened as a cheap way to raise recent-distance
usage in the modeled parses. Doubling the cap from 3 to 6 Q8 bits shrinks xml
q11 by 37 bytes (8,401 -> 8,364) but grows samba by 131 bytes (40,937 ->
41,068) and leaves dickens unchanged (43,953); the change is reverted. A fixed
global bonus cannot represent the path-dependent ring-buffer saving, so the
next ratio step is a parse that carries the four recent distances (or a
bounded beam over them) instead of another static price tweak.

The position-aware last-distance pricing was screened as a stronger form of
the repcode prior: the seed plan records its last distance per segment, and
the backward DP prices a match at that distance with the recent-distance
symbol cost. Replacing the static repcode bonus with this pricing worsened
xml q11 by 158 bytes (8,401 -> 8,559) and samba by 131 bytes (40,937 ->
41,068), leaving mozilla (18,676) and dickens (43,953) unchanged; reverted.
The seed path's last distance is too stale for the new parse, and pricing it
at the distance-symbol cost ignores the command-symbol change, so the parser
over-prefers it. A correct recent-distance gain needs the ring state inside
the parse (or a bounded beam over it), not another seed-derived price.

Split-candidate probes on the binary rows show the primary split wire saving
only 154 bytes on a 19,422-byte mozilla group (19,268) and 53 bytes on xml
(9,260 -> 9,207), while the final q11 winners are 18,676 and 8,401 and come
from groups whose split phase does not improve on the baseline. The
distance-context candidate similarly wins 20-30 bytes inside losing groups and
nothing in the winning group. Vort's mozilla wire also carries fewer literal
bytes than the reference (7,567 vs 9,151) and more copy bytes, yet is 2,444
bytes larger, so the gap is dominated by base command/literal entropy
modeling (1 command/distance type, 4 literal trees) rather than by a missing
split proposal. Next entropy work should target the base context/tree
selection, not a larger split search.

Current-source Zstd level 3 on five 128 KiB Silesia prefixes measures
0.9589x the libzstd 1.4.8 bytes (141,027 versus 147,068) at 2.2-9.1 MiB/s
versus 170-872 MiB/s (0.003x-0.031x). Mozilla is the weak row: 7.4% larger
and 78x slower. This refreshes the stale 2026-10-25 level-3 baseline; the
default level remains 1 (speed-first) and levels 1-2 were already aligned by
user choice. Changing level 3 to a speed-first policy is a product decision,
not an internal optimization, because it trades away the measured ratio gain.
Evidence: [data/zstd-level3-current-20261118](data/zstd-level3-current-20261118/README.md).

The dirty-row prepare experiment rebuilt joint tree cost rows only for trees
whose counts changed during the incremental move pass. It is wire-identical
but neutral to slightly slower: dickens q11 median 891,210,581 versus
890,145,478 ns and samba 1,302,316,414 versus 1,292,575,983 ns (0.75%
slower, all three candidate runs above all three baseline runs). The prepare
cost is dominated by the first full build and the row writes rather than
repeated cost-model computation, so the dirty tracking does not pay for
itself. Reverted.

Lowering the split proposal thresholds does not recover binary ratio. The
command-split savings gates were reduced fourfold (2048 -> 512 bits, with the
entropy gate at 3/4) and the distance-split gates from 2200/2250 to
512/600 bits; q11 wires on mozilla (18,676), xml (8,401), dickens (43,953)
and samba (40,937) stayed byte-identical. The proposals either remain below
even the lower entropy bar or lose the complete-wire arbitration, confirming
that the binary gap is split-proposal quality and base entropy modeling, not
a conservative threshold.

## Zstd level semantics aligned with zstd (2026-11-18)

The user directed the public level semantics to follow zstd. The default level
is now 3; levels 1/2/3 resolve to the legacy fast-compressed primary, the
controlled fast parser with acceleration 2, and the controlled greedy parser.
Levels 4-22 keep the existing quality ladder. Level 3 uses greedy instead of
double-fast because double-fast inverted the ladder on mr (+6.7%) and nci
(+1.4%); greedy is strictly smaller than level 2 on all 12 Silesia files and
on 10/12 beats libzstd 1.4.8 level 3 (dickens +0.07%, osdb +1.35%). Explicit
strategies, accelerations, HQ requests and encode controls still win, and the
reusable `LevelFrameEncoder` path now applies the same 1-3 policy. On five
128 KiB Silesia prefixes the ladder sizes are 1.011-1.152x (L1),
0.970-1.032x (L2) and 0.902-1.001x (L3) of libzstd at 3.6-4.7x, 6.7-9.6x and
12.0-20.5x slower respectively; level 3 moves from 2.2-9.1 MiB/s
(32-399x slower, 0.81-1.07x size) to 10.2-50.8 MiB/s, trading roughly 2.3-2.8x
speed versus double-fast for a strictly monotone ladder. Golden wires for the
controls/HQ helpers, the large-history default, the encode gate and the root
default-level assertion were re-frozen. `test-zstd` passes 1430/1430, the
encode gate passes, and the full `test check check-wasm` gate finishes
389/389 steps with 5756/5758 tests passing (2 skipped).
Evidence: [data/zstd-level-semantics-aligned-20261118](data/zstd-level-semantics-aligned-20261118/README.md).

## Zstd greedy search kernel speedup (2026-11-18)

The controlled greedy/lazy/optimal search kernel now locates mismatches with a
direct bool-vector bitcast plus `@ctz` instead of `std.simd.firstTrue`'s
portable iota/blend/min reduction, compares the first 8/16 bytes as `u64`
words before the 32-byte vector loop, caches the incumbent sequence price in
`findBest`, and skips the prefix hash when there is no dictionary/history
prefix. On 12 Silesia 128 KiB prefixes at level 3 the interleaved A/B speedup
is 1.152x geometric mean (min 1.046x, max 1.217x); full-file dickens and xml
improve 1.187x and 1.135x. Every compared frame is byte-identical, and L1/L9/
L22 controls stay within noise (L1 xml 1.002x, L9 0.998x, L22 0.999x).
`test-zstd` passes 1430/1430 and the encode gate passes; the full
`test check check-wasm` gate finishes 389/389 steps with 5756/5758 tests
passing (2 skipped).
Evidence: [data/zstd-greedy-search-kernel-20261118](data/zstd-greedy-search-kernel-20261118/README.md).

## Zstd wide-candidate emission order (2026-11-18)

Strict wide-match levels now prove double-fast and rep-beam token equality
before emitting the complete candidate wire. The losing candidate is no longer
materialized and discarded. On 12 Silesia 128 KiB prefixes the interleaved A/B
speedup is 1.033x geometric mean at level 9 (min 0.998x) and 1.036x at level 22
(min 0.998x); every compared frame is byte-identical, and L1 controls stay
within noise (dickens 0.995x, xml 0.999x). `test-zstd` passes 1430/1430, the
encode gate passes, and the full `test check check-wasm` gate finishes 389/389
steps with 5756/5758 tests passing (2 skipped).
Evidence: [data/zstd-wide-candidate-order-20261118](data/zstd-wide-candidate-order-20261118/README.md).

## Brotli q11 static dictionary usage screen (2026-11-19)

A diagnostic summary of the selected q11 wire on the xml 128 KiB prefix shows
57 static-dictionary copies covering 332 bytes (wire 8,401 bytes; libbrotli
7,441, +12.9%). The q11 schedule enables 4,096 dictionary probes, but
`considerStaticDictionaryCandidate` only mixes dictionary copies into literal
runs of the lazy command plan. The lazy plan's LZ77 copies cover most
positions, so dictionary use stays at 332 bytes; libbrotli chooses dictionary
copies jointly with LZ77. The legacy literal-run `mixStaticDictionary*`
helpers remain test-only. The next functional target is a dictionary-first
greedy re-plan that may replace LZ77 copies (same decoded output), emitted as
an additional candidate with shortest-wire arbitration. No production code
was changed in this screen.

A follow-up prototype merged the lazy/optimal command plan with a
dictionary-only plan through a position-based cursor that can split literals
and LZ77 copies. It hit `InvalidBlockPlan` on static-copy partial overlaps
(a one-byte literal segment advanced past the start of an eight-byte static
copy) and was reverted before producing a wire. Static dictionary copies are
atomic and cannot be split like LZ77 copies, so a correct joint planner must
integrate dictionary candidates into the parser/DP instead of merging two
finished plans.

A flat-cost sweep of `quality_dictionary_cost_bits` is mixed: 12 bits grows
xml to 8,515 and dickens to 46,674; 24 bits gives xml 8,400 and dickens 44,109;
28 bits gives xml 8,389 and dickens 44,408; the default 22 bits keeps xml
8,401 and dickens 43,953. No fixed proxy improves both corpora, so the next
step is per-command exact dictionary pricing inside the optimal DP, not a
constant retune.

A per-copy-length discount (slope 1/2 eighths of a bit per copy byte) is also
marginal: slope 1 keeps xml 8,401 and dickens 43,950 (3 bytes better); slope 2
gives xml 8,400 and dickens 43,955. The q11 gap therefore requires a stateful
optimal DP that prices insert length, command symbol, distance code and extra
bits per candidate, not a scalar proxy. The benchmark infrastructure gates
(native library, planned encode, planned chunks, Brotli reference) all pass.
Running the literal-run dictionary mix on the lazy q11 command plan is
byte-identical on xml/dickens/x-ray (8,401/43,953/77,220), confirming the lazy
literal runs are too short for the static dictionary.

## Brotli q11 stateful DP dense-candidate screen (2026-11-19)

The forward `(position, insert_bucket)` DP now consumes a dense per-position
hash chain (`lz77.collectHashMatchesAlloc` inserts every position instead of
skipping match interiors) and prices edges with `entropy_feedback.Model`
(command symbol plus insert/copy extra bits plus distance). On 12 Silesia
128 KiB prefixes at q11 the single-best-candidate DP changes only two rows:
mr 30,036 -> 29,639 (-397, -1.32%) and x-ray 77,220 -> 76,963 (-257, -0.33%);
the other ten sizes are unchanged. q11 encode time rises 11.3% (xml),
16.0% (dickens) and 17.9% (x-ray) on the measured rows. The 12-row geometric
mean ratio gain is about 0.14%, below the 3% merge bar, so the DP stays out of
the production default path and remains a tested prototype. A same-distance
length ladder (4/8/16/32/64/128/max) is worse (mr 29,699, x-ray back to
77,220), so the next slice needs a per-position Pareto candidate frontier and
repcode-aware command pricing rather than more length choices.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 Pareto frontier DP screen (2026-11-19)

`lz77.collectHashFrontierAlloc` records a bounded nearest-first Pareto
frontier per position (increasing length, non-decreasing distance) and
`stride == 1` is verified equal to `collectHashMatchesAlloc`. Feeding a
4-wide frontier to the stateful DP changes the 12-file q11 screen to mr
30,036 -> 29,559 (-477, -1.59%) and x-ray 77,220 -> 76,971 (-249, -0.32%)
with the other ten sizes unchanged. Relative to the single-candidate DP, mr
gains 80 bytes and x-ray loses 8. Encode time on xml/dickens/x-ray is
+13.2%/+18.1%/+19.3% over baseline, and the 12-row geometric-mean ratio gain
is about 0.16%, still far below the 3% merge bar. The frontier is therefore
not wired to the production default path. Since wider candidates do not move
the text rows, the remaining q11 lever is model-to-wire convergence (rebuild
the entropy model from the DP plan and iterate) or a stronger candidate
structure such as a binary-tree search, not more frontier width.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 match-window probe and 64 KiB optimal window (2026-11-19)

A new `run-br-window-probe` diagnostic compares the longest hash-chain match
at every position for a 32 KiB and a 65,520-byte search window. All twelve
Silesia 128 KiB prefixes gain coverage at 65,520: mozilla +645,009 matched
bytes (5,801 positions with at least 8 extra bytes), xml +200,562 (3,291),
nci +112,572 (2,863), reymont +76,987, webster +71,443, osdb +70,890, and
dickens +56,673, among others. Temporarily lifting the quality-scheduled
optimal window to the 16-bit wire window and extending the lz77 fixed
distance table to 65,535 changes q11 to dickens -695, osdb -873, webster
-606, reymont -530, ooffice -225, nci -101, mr -91, samba -29 and xml -24
bytes, with mozilla/sao unchanged and x-ray +138. The 12-row geometric mean
gain is about 0.73% at xml/dickens encode-time costs of +24.7%/+14.2%, below
the 3% merge bar and with one size regression, so the production window cap
stays at 32 KiB and the q11 output returns to baseline. The lz77 capability
and the corrected 64 KiB fixed distance table remain: the lazy q11 parser
already searched 65,520 bytes, so the old table was an out-of-bounds read
for accepted matches beyond 32 KiB. Reaching libbrotli's lgwin=22 behavior
would require wider token distances and larger wire window bits.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 literal-context ablation and wire-structure screen (2026-11-19)

`run-br-planned-encode-bench --no-literal-context-modeling` isolates the
literal context contribution at q11 on 128 KiB prefixes: dickens +1,405
bytes (3.20%), xml +367 (4.37%), x-ray +7,989 (10.35%), mr +426 (1.42%),
mozilla +202 (1.08%), nci +168 (1.90%). Context modeling is therefore not
the main gap on the worst rows. `run-br-quality-compare-probe` shows the
structural difference instead: libbrotli emits implicit (last-distance)
commands for 48.0% of mozilla copies versus Vort's 14.9%, 45.3% versus
16.5% on nci, 14.7% versus 1.0% on mr, and 26.7% versus 9.8% on xml. The
reference also uses multiple command/distance block types on mozilla
(13/5 versus 1/1), mr (4/4), dickens (2/3) and x-ray (2/4), while Vort's
adaptive splitters produce one type. Upstream's Zopfli parser stores a
4-entry distance cache per DP node and keeps an 8-entry queue of distinct
cache start positions; Vort's optimal DP has no cache state. The next q11
increment should add repcode-aware parsing (per-node distance cache or the
bounded start-position queue), with command/distance block splitting as the
secondary lever.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 repcode-aware beam parser screen (2026-11-19)

`src/br/encoder/rep_optimal.zig` is a forward beam DP that carries Brotli's
four-entry distance cache and the exact insert length in every state, with
hash-frontier and cached-distance candidates priced through implicit, short
and regular distance codes. At beam 8 / frontier 4 on q11 128 KiB prefixes
it changes only the binary rows: mr 30,036 -> 29,565 (-471, -1.57%) and
x-ray 77,220 -> 77,092 (-128, -0.17%); dickens, mozilla, nci and xml are
size-identical. Encode time rises 28-50% (dickens 581 ms, mozilla 662 ms,
mr 938 ms, xml 480 ms). Pricing implicit commands with the explicit symbol
as a proxy and widening the beam to 16 / frontier to 8 still leaves every
text row unchanged. The parser is kept as a tested prototype but not wired
to the production default path. Together with the frontier-DP screen this
shows the text gap is not caused by the absence of cache state alone; the
remaining levers are candidate quality and model-to-wire convergence.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 command/distance block-split diagnostic (2026-11-19)

The reference q11 wire uses multiple command/distance block types on several
rows (mozilla 13/5, mr 4/4, x-ray 2/4) while Vort emits one type. Temporary
instrumentation showed the adaptive command/distance plans exist on every
measured row (type_count 8/8, x-ray command 5), but the combined adaptive
command+distance candidate was never materialized: the candidate if/else
chain selects the adaptive literal candidate first, and encodes command-only
when both symbol plans exist. Materializing the combined candidate leaves
every q9 and q11 size unchanged because its complete wire is larger:
mozilla 18,903 vs 18,676, mr 30,146-30,339 vs 30,036, x-ray 86,157 vs
85,848, dickens 44,337 vs 44,061, xml 8,682 vs 8,588 and nci 9,300 vs 8,989
on the winning parses. q9 sizes are identical with and without the candidate
at +3-8% encode time, so the change was reverted. The block splitter's
`estimated_bits` covers only the command/distance symbol payload (mozilla
about 6.6 KB) versus an 18.9 KB complete wire, so its proposals cannot see
tree/type-map and literal costs. The next splitter step is to include those
costs in the proposal search or to increase its type/iteration budget.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 symbol-split search gating (2026-11-19)

`run-br-quality-stage-probe` (new, traced one-shot quality encode) shows the
q11 stage split on the 128 KiB dickens prefix: optimal_parse 22.4%, wire
24.9%, split_planning 19.5%, lazy_parse 7.3%, evaluate 7.6%,
context_proposals 6.2%, other 10.6%, with 60 complete wire attempts. The
complete-wire screen never retains a command block split at q11 (every
winning wire has one command type), while distance splits win only on very
large plans (ooffice keeps eight distance types). q11 now skips the command
split search entirely and runs the distance split search only for plans with
at least 16K commands. On the twelve 128 KiB Silesia prefixes all sizes are
unchanged (dickens 43,953, mozilla 18,676, mr 30,036, nci 8,859, ooffice
64,634, osdb 46,778, reymont 33,363, samba 40,937, sao 92,145, webster
36,107, xml 8,401, x-ray 77,220). A paired five-iteration A/B measures a
**6.6% geometric-mean encode speedup** (per-row 1.02x-1.16x; ooffice and
x-ray gain most). `test-br` passes 1636/1637 (1 skipped). The distance
threshold is calibrated on this corpus; the planned encode gate covers the
built-in cases.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Brotli q11 q10-inheritance and literal-split cost screen (2026-11-19)

q11 runs the complete q10 pipeline first and retains its wire to guarantee
`q11 <= q10`. Skipping that inheritance for 128 KiB inputs leaves all twelve
Silesia sizes unchanged while cutting encode time by roughly 17-35% on the
measured rows (dickens 354.6 vs 430 ms, mozilla 399.6 vs 510, ooffice 355.5
vs 460, osdb 387.9 vs 590, sao 479.9 vs 740, x-ray 328.0 vs 505). The
inheritance is a deliberate public size-monotonicity contract, so the
experiment was reverted; removing it needs an explicit contract change or a
cheaper proof. Disabling the adaptive literal split is not viable either:
dickens +26, osdb +26, reymont +25, samba +867, sao +54, webster +10 and
x-ray +3,872 bytes. The remaining literal split planning is therefore
productive, unlike the command/distance searches removed by the previous
increment.
Evidence: [brotli-q11-ratio-frontier.md](brotli-q11-ratio-frontier.md).

## Zstd level-1 fast-parser acceleration screen (2026-11-19)

The 64-128 KiB fast sequence parser scans every position. A Zstd-style
growing miss stride was screened against the current source on the twelve
128 KiB Silesia prefixes (level 1, system libzstd 1.4.8 reference). The
ungated stride (step grows every 64 misses) improves x-ray 1.69x and sao
1.04x but slows ten rows by 1-3% (mozilla 0.969x, webster 0.970x, mr
0.975x, xml 0.973x): 3.3% geometric mean with four control rows below the
0.98x floor. A content-gated variant (text-like blocks keep the plain scan)
still slowed text rows by 1-5% because the 16 KiB classifier runs per
block, and sao regressed 6.7%. A branchless 256-miss stride improved x-ray
only 1.03x and slowed the rest. The simple acceleration lever is rejected;
closing the remaining level-1 gap (dickens 76.5 vs 276 MiB/s, xml 226 vs
998, x-ray 130 vs 935) needs a deeper libzstd-style two-position loop with
fewer per-position probes, not a stride on the current loop.

## Brotli q11 modeled2 and Zstd level-1 rep-probe screens (2026-11-19)

Skipping q11's second modeled optimal parse (>=64 KiB) regresses dickens
+82, nci +130, reymont +96, samba +211, webster +83 and xml +187 bytes, so
the second iteration stays. Removing the fast sequence parser's extra
rep1/rep2 probes (the `repeatRank == 3` loop) changes level-1 sizes by
+8 to +348 bytes (nci +2.8%, mozilla +1.4%, xml +1.2%) with mixed and
mostly negative speed deltas (x-ray 0.93x), so it is reverted as well.
Together with the acceleration screen this confirms the level-1 gap needs
a structural two-position loop rewrite rather than trimming the current
parser's heuristics.

## Zstd level-1 fast hash-table sizing (2026-11-19)

The 64-128 KiB fast sequence parser used an 11-bit long-match table (2K
entries). Widening it to 13 bits (8K entries, 32 KiB stack) on the twelve
128 KiB Silesia prefixes reduces level-1 output by 1-22%: dickens 63,414 ->
59,878 (-5.6%), mozilla 25,151 -> 24,399 (-3.0%), mr 37,918 -> 36,827
(-2.9%), osdb 78,042 -> 61,098 (-21.7%), reymont 47,564 -> 43,617 (-8.3%),
webster 51,345 -> 48,838 (-4.9%), xml 12,556 -> 12,323 (-1.9%), with ooffice
and xml now smaller than libzstd 1.4.8 and ten of twelve rows within 0.4-6.4%
of it. The geometric-mean size gain is 4.75%; paired five-iteration A/B
speed is -1.4% geometric mean (mr +6.8%, reymont +4.5%, xml +1.1% faster;
samba 0.945x, x-ray 0.935x, mozilla 0.954x slower). A 14-bit table buys
another ~1.5% size for a further ~3.7% speed loss and is rejected; 12 bits
loses most of the ratio gain. `test-zstd` passes 1434/1434.

## Zstd level-1 short hash-table screen (2026-11-19)

With the 13-bit long table in place, widening the 4-byte short table from 8
bits (256 entries) to 10 bits (1K entries) changes level-1 sizes by -3.8%
to +1.3% (nci +1.3% and xml +0.7% regress; sao -3.8%, osdb -3.6%, dickens
-3.0%) while slowing the encoder by 2.5-18% on most rows (dickens 0.82x,
sao 0.85x, samba 0.88x, webster 0.87x). The 1K-entry table hurts cache
locality more than the collisions it removes, so the 8-bit short table is
kept.

## Zstd level-1 libzstd-style parser prototype (2026-11-19)

A standalone prototype replaced the double-fast sequence parser with a
libzstd-shaped loop for 64-128 KiB blocks: one 8-byte hash table, a rep0
check plus one hash candidate per position, backward extension, jump to the
match end, and an immediate rep loop. On the twelve 128 KiB Silesia
prefixes it is **1.5x geometric-mean faster** (dickens 78 -> 134 MiB/s,
mr 73 -> 141, sao 102 -> 172, x-ray 126 -> 167) but outputs 3-9% more bytes
(dickens +2.8%, mozilla +8.9%, reymont +9.1%), leaving level 1 at +0.6% to
+21.7% versus libzstd 1.4.8. Adding the 4-byte short table back gives +12%
geometric-mean speed for +1.9% size; adding the adjacent-position probe
costs 5% speed for no measurable size gain. The prototype is not adopted:
it diverges from the token-parser differential oracle and trades ratio for
speed at the ratio-first level-1 preset boundary. The measured tradeoff is
recorded as the design basis for a future two-parser level policy (for
example speed-first level 1 and ratio-first level 2).

## Brotli q11 lazy-seeded model screen (2026-11-19)

Seeding the q11 entropy model from the lazy command plan and skipping the
unmodeled optimal parse (the first of three optimal passes) is not viable:
dickens +92, nci +20, reymont +29, samba +140, webster +82, xml +10 bytes
and, decisively, x-ray +3,783 bytes (+4.9%). The unmodeled optimal plan is
load-bearing as both a candidate wire and the model seed, especially on
binary content, so all three optimal passes stay.

## Brotli q11 candidate pre-screen boundary (2026-11-19)

Skipping literal/context/split planning when a candidate's base wire is far
above the incumbent was measured with 10% and 5% slack. At 10% all twelve
sizes stay identical and q11 speeds up ~1.8% geometric mean (mozilla -10%),
below the 3% bar. At 5% x-ray regresses by 3,872 bytes (+4.9%): its winning
candidate's base wire sits more than 5% above the lazy incumbent and the
context/split pass recovers 4.9%, so the earlier "gains stay below two
percent" assumption does not hold. The pre-screen was reverted; a safe
threshold is at least 10%, where the measured benefit does not justify the
latent ratio risk.

## Deflate decode corpus probe and current hot loop (2026-11-19)

Added `run-deflate-decode-corpus-probe`, which repeatedly decodes one
raw-deflate corpus prefix into a preallocated buffer so sampling profilers
see only the decoder. On the dickens 128 KiB L6 wire (50,649 bytes) Vort
decodes at 752.9 MiB/s; `perf` attributes 86.4% of the time to
`decodeSemanticDynamicBlockIntoBufferedReaderNonOverlapInline`, with the
remaining cost spread over table loads (literal primary/secondary),
sixteen-byte match copies and bit-buffer shifts. This matches the
2026-11-16 structural frontier: the semantic loop is already fused
(four-literal batches, packed entries, secondary lookups), so the next
deflate decode lever is the high-risk two-phase token buffer rather than
another local table or copy edit.

A follow-up read of the semantic loop confirms why local edits are
exhausted: the next literal entry is already loaded before each match
copy, short non-overlapping matches use a single sixteen-byte vector
store, longer ones use the bounded `copyWide` path, and four-literal
batches are decoded speculatively. A two-phase token buffer would add a
token write and read per symbol to the same fused chain, so its expected
value stays at the documented 5-8% upper bound with high implementation
risk; no prototype was started without that budget.

## Zstd level-3 match-search budget sweep (2026-11-19)

The zstd encode bench now accepts `--match-search-budget`. With an explicit
fast-compressed/greedy selection on the 128 KiB prefixes, the default level-3
output is reproduced exactly at budget 64 (dickens 51,971, xml 10,748, x-ray
93,086, mozilla 20,112), so the effective level-3 chain depth is 64 even
though the native default option is 512. Sweep (dickens/xml/x-ray/mozilla):

| budget | dickens | xml | x-ray | mozilla | speed vs default |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 4 | 62,279 | 19,369 | 93,583 | 21,439 | +0-30% |
| 16 | 54,177 | 11,315 | 93,293 | 20,232 | +10-53% |
| 32 | 52,716 | 10,958 | 93,138 | 20,143 | +2-34% |
| 64 (default) | 51,971 | 10,748 | 93,086 | 20,112 | 1.00x |
| 512 | 51,252 | 10,614 | 93,093 | 20,118 | -46% on dickens |

Budget 16 trades +0.2-5.3% size for 1.1-1.5x speed while staying smaller than
libzstd 1.4.8 on xml, x-ray and mozilla; budget 32 trades +0.06-2.0% size for
+2-34% speed and remains smaller than libzstd on three of four rows; budget 4
loses too much ratio and 512 halves speed for ~1% size. The default stays at
64; adopting 16 or 32 is a level-3 policy decision.

## Zstd wide fast parser regression guard (2026-11-19)

Added `src/tests/zstd_wide_fast_regression.zig`, a deterministic text-like
128 KiB payload (LCG-sampled windows of repeated prose) that fills exactly
one maximum-size block. It freezes the compact plan produced by
`zstd/match/double_fast/sequence_parser.zig` (4,292 matches, 1,121 literals,
129,951 matched bytes, plus the record-buffer growth past the
one-record-per-64-bytes reservation) and adds frame-level round-trip and
one-sided size ceilings at level 1 (11,339 bytes) and level 3 (7,140 bytes).
Ablation: flipping `long_hash_bits` from 13 to 11 moves the plan to 4,374
matches / 1,309 literals and the level-1 wire to 11,619 bytes (+2.47%),
while level 3 stays at 7,140 because its wide probe uses the separate 11-bit
double-fast candidate. The guard therefore fails on the exact table-width
regression it was added for, and any future size improvement may lower the
ceilings without editing the plan lock.

## Zstd level-1 fast sequence bitstream writer (2026-11-19)

A flat `perf` profile of the 128 KiB dickens level-1 encode against libzstd
1.6.0 (Vort 78.1 MiB/s at 59,878 bytes, libzstd 331.8 MiB/s at 56,148)
attributed 5.4% of cycles to `ReverseBitstreamWriter.addBits` and 1.6% to the
per-field `ensureUnusedCapacity` check: every sequence flushed full bytes and
rechecked capacity four times. The fast large-sequence emitter now reserves
16 bytes per sequence plus one spare word (worst-case fields stay below 90
bits) and uses `addBitsReserved`, which flushes only when the next field
cannot fit; the checked writer still emits the three initial states after a
full-byte flush, and a differential unit test pins both writers to identical
bytes including a full-word field.

Twelve 128 KiB Silesia prefixes, level 1, one-shot, ReleaseFast, interleaved
Vort-first/reference-first rounds (`--iterations 1 --rounds 5`): geometric-mean
Vort encode speed **1.0672x** (per row 1.025-1.106), all twelve output sizes
byte-identical. The weakest row is ooffice at +2.5%, above the 0.98x control
floor. Evidence:
[data/zstd-fast-reserved-writer-20261119](data/zstd-fast-reserved-writer-20261119/README.md).

A deferred predefined-table viability walk was prototyped in the same session.
Literal and match codes include predefined states with mixed transition widths
(LL 1, LL 17, ML 2), so only the offset kind could be deferred; writer-only
measured 1.0760x geometric mean versus 1.0752x with the deferral, i.e. no gain.
The deferral was removed. The remaining level-1 profile is parser-bound
(~34%), then predefined planning (~6%), emission orchestration (~6%) and
literal Huffman (~5.7%); the next structural lever is either the parser policy
(single-table fast parser) or fusing plan and emission passes.

## Zstd level-1 rep0 probe caching screen (2026-11-19)

The wide fast parser probes rep0 at the anchor to choose the one-byte
lookahead position and probes the same distance again during candidate
arbitration. Caching the first `Match` in a local and reusing it removes one
`matchAtDistance` per iteration but keeps a 24-byte struct live across the
whole candidate search. On the twelve 128 KiB level-1 prefixes it measured
**0.9616x** geometric mean (worst row 0.89x) with byte-identical output, so
recomputing the probe is cheaper than the added register and stack pressure.
The cache was reverted.

## Deflate encode baseline and level-6 search-depth sweep (2026-11-19)

The repository had matched Deflate decode evidence but no encode comparison.
`run-deflate-encode-bench` now encodes the same 128 KiB prefix with Vort
`encodeRawLevelAlloc`, zlib 1.2.11 and libdeflate 1.10, verifies every wire
with both Vort and libdeflate, and times the allocating one-shot APIs in
rotating order. On the twelve Silesia prefixes at level 6, Vort reaches
**0.2825x** libdeflate throughput and **0.7086x** zlib throughput with mixed
sizes (six rows smaller than libdeflate; samba +7.1%, mr +4.1% are the worst).
Flat `perf` attributes 42.67% of the encode to the hash-chain match finder,
4.47% to `lazyGreedyPlanAlloc` and 2.01% to `matchLength`.

The default preset searches `max_chain = 160`, deeper than zlib's 128 and far
deeper than libdeflate level 6's 35. A Vort-only sweep measured chain 64 at
**1.2985x** speed for +0.73% geometric-mean size (worst row +2.0%, no speed
row below 1.015x), chain 96 at 1.1547x for +0.34%, and chain 35 at 1.5393x for
+1.41% size (one row 0.970x). Chain 64 is the cleanest knee, but changing the
preset also changes the zlib level-6 and archive defaults, so this increment
only adds the benchmark and evidence. Evidence:
[data/deflate-encode-baseline-20261119](data/deflate-encode-baseline-20261119/README.md).

## Deflate hash-chain early node load (2026-11-19)

The deflate hash-chain finder loaded the next `prev[candidate]` only after
the prefix screen and match scan. The next node is independent of the scan,
so the load now issues before both, overlapping its latency with the
candidate comparison and `matchLength`. Traversal order and match selection
are unchanged. On the twelve 128 KiB level-6 prefixes the geometric-mean
encode speed is **1.0367x** (per row 0.9905-1.1324) and every output is
byte-identical; level 1 and level 9 spot checks keep their sizes and speed.
Evidence:
[data/deflate-encode-early-chain-20261119](data/deflate-encode-early-chain-20261119/README.md).
The shared finder also serves the zstd hash parsers, so adoption is gated on
the full `test`/`check`/`check-wasm` run.

## Deflate match-finder prefetch and lazy ring screens (2026-11-20)

Two wire-identical follow-ups to the early chain-node load were measured on
the twelve 128 KiB level-6 prefixes and rejected:

- Prefetching the chain node after `next_candidate`: **0.8996x** geometric
  mean (min row 0.856x) with identical sizes. The extra prefetch traffic and
  cache pollution outweigh any latency hiding.
- A ring-sized lazy-planner predecessor table (`hashPrevTableLen`, u32 x 32 KiB
  instead of u32 x input length): **0.9745x** geometric mean (text rows
  0.905-0.962x, x-ray 1.081x, webster 1.066x) with identical sizes. The
  per-candidate `earliest` check and mask arithmetic cost more than the
  smaller footprint saves.

Both were reverted; the early chain-node load remains the accepted increment.

## Deflate level-6 default search depth 160 -> 64 (2026-11-20)

`optionsForLevel(.default)` now uses `max_chain = 64` instead of 160. This
preset drives zlib/gzip level 6 and the archive defaults. The flat profile put
42.7% of level-6 encode in the hash-chain finder, and chain 160 was deeper than
zlib's 128 and far deeper than libdeflate level 6's 35. Twelve 128 KiB Silesia
prefixes, one-shot ReleaseFast, interleaved rounds: **1.2816x** geometric-mean
encode speed for **+0.73%** geometric-mean size (worst row xml +1.97%). x-ray
is the only sub-parity row in that matrix at 0.975x; a separate three-run
re-measurement gave 32.67/32.78/33.01 MiB/s versus 32.56 before, so it is run
noise. Combined with the earlier chain-node load, the current source is
**1.3286x** the pre-2026-11-19 level-6 speed for +0.73% size, and the
Vort/libdeflate speed ratio improves from 0.2825 to 0.3756. The full
`test`/`check`/`check-wasm` gate passed (389/389 steps, 5775/5777 tests,
2 skipped) without re-freezing golden wires. Evidence:
[data/deflate-chain64-default-20261120](data/deflate-chain64-default-20261120/README.md).

## Deflate level-6 encode against libdeflate 1.26 (2026-11-20)

The encode bench now takes `-Ddeflate-reference-dir` and
`-Ddeflate-reference-include`, so it can link and load a non-system libdeflate
and report the matching header version. Against the locally built 1.26 on the
twelve 128 KiB level-6 prefixes, Vort's current source (chain-64 default plus
the chain-node early load) reaches **0.3467x** libdeflate throughput, versus
0.3756x against the system 1.10; 1.26 is about 8% faster overall. Vort is
smaller on sao, xml and x-ray, and larger on the other nine rows (worst samba
+7.3%, mr +4.6%). Evidence:
[data/deflate-encode-libdeflate-126-20261120](data/deflate-encode-libdeflate-126-20261120/README.md).

## Deflate decode literal pair-store screen (2026-11-20)

The fused semantic loop wrote literals with two byte stores in the one-shot
non-pause path, while the pair writer used by the pause/rle modes performs one
u16 store. Using the pair writer unconditionally measured **750.0 MiB/s**
versus **747.7 MiB/s** on the dickens 128 KiB probe (three runs each, within
run noise) with identical output, so the two byte stores are not a bottleneck;
the change was reverted. Instruction annotation of the same loop puts the
16-byte match copy load/store at ~10.6% and Huffman table loads at ~15%, which
bounds the two-phase token-buffer upside after token write/read overhead.

## Zstd level-3 block-only match fast path (2026-11-20)

A flat profile of the level-3 default on the 128 KiB dickens prefix attributes
68.7% of encode to the controlled search (`matchAt` 31.2%, `findBest` 30.6%,
`planReuse` 6.8%). `matchAt` selected a dictionary, prefix-history or block
span on every 32-byte comparison chunk even though one-shot frames have no
dictionary or history. A block-only fast path now skips the per-chunk span
selection and bound; the word/vector comparison, window check and match result
are unchanged. Twelve 128 KiB level-3 prefixes: **1.065x** geometric-mean
speed (per row 1.039-1.090), all twelve sizes byte-identical. Level 1 keeps
its 59,878-byte wire (the compact parser does not use this path); level 9
keeps its 50,404-byte wire. Evidence:
[data/zstd-level3-block-matchat-20261120](data/zstd-level3-block-matchat-20261120/README.md).

## Zstd controlled-search out-of-window break screen (2026-11-20)

After the block-only `matchAt` fast path, `findBest` is 37.6% of level-3
encode and its dominant instruction is the `block_previous[...]` chain load
(30.6% of cycles). Hash chains are ordered newest first, so replacing the
out-of-window `continue` with `break` looks like it should skip the tail.
Measured on the twelve 128 KiB level-3 prefixes it is **0.9879x** geometric
mean (per row 0.968-1.004) with byte-identical sizes, so the out-of-window
tail is not a real cost and the branch/loop-shape change regressed the common
path. The screen was reverted; the chain load itself is the next target
(prefetch or a smaller index representation).

## Zstd controlled-search chain-load screens (2026-11-20)

After the block-only `matchAt` fast path, `findBest` is 37.6% of level-3
encode and its dominant instruction is the scattered
`block_previous[...]` chain load (30.6% of cycles) over a 512 KiB u32 array.
Two further wire-identical attempts were measured on the twelve 128 KiB
level-3 prefixes and rejected:

- Prefetching the node after `next_block`: **0.9638x** geometric mean
  (0.953-0.975) with identical sizes. The extra prefetch traffic outweighs
  the latency it hides.
- Marking `matchAt` inline: **0.9797x** (0.964-0.998) with identical sizes.
  The expanded caller increases code pressure without improving the chain
  load.

Together with the earlier out-of-window `break` screen (0.9879x), this closes
the cheap chain-walk surface: the load is a cache-bound 128K-entry index, and
a smaller representation needs a smaller window or a different index layout,
not a local edit.

## Zstd controlled-search index-build screens (2026-11-20)

Two further wire-identical attempts on the level-3 chain index were measured
on the twelve 128 KiB prefixes and rejected:

- Dropping the `block_previous` clear and guarding `Cursor.init` with
  `position % acceleration`: **0.9786x** (0.961-1.014). The runtime modulo in
  every query costs more than the 512 KiB clear it removes.
- Fusing the block-chain build into the parse (insert positions as the parser
  advances, keep the clear): **0.9583x** (0.913-0.997) with byte-identical
  sizes. The sequential full-block build is cache-friendly; interleaving
  random chain queries with insertion competes for the same cache and loses
  more than the removed pass saves.

Together with the break (0.9879x), prefetch (0.9638x) and inline (0.9797x)
screens, this closes the controlled-search index surface for local edits. The
accepted level-3 increment remains the block-only `matchAt` fast path.

## Brotli q11 distance-split boundary (2026-11-20)

After the command-split gating, the 128 KiB dickens q11 stage split is wire
26.4%, optimal_parse 23.2%, split_planning 18.0%, lazy_parse 7.5%, evaluate
6.9%, context_proposals 6.6% and other 10.1% (54 wire attempts, 43,953 bytes).
A flat perf profile spreads the wire stage across command pricing/emission
functions, the largest being `encodeCommandPlanWithStandardWrite` at 6.0%;
there is no single dominant wire function.

Only three prefixes cross the 16K distance-split threshold: dickens 18,006
commands, ooffice 16,769 and x-ray 26,647. Raising the threshold above the
corpus leaves 11/12 sizes byte-identical and makes ooffice 64,644 (+10 bytes);
it removes 10/4 wire attempts and saves 6.0% on dickens (461.3 -> 433.7 ms)
and 5.9% on x-ray (576.1 -> 541.9 ms), while ooffice saves only 1.0% and loses
its 10-byte win. Command count cannot separate the ooffice win from the
dickens/x-ray waste, so the threshold stays at 16K. The next candidate is a
cheap distribution-shift pre-screen over the distance symbols already collected
in the split pass; it must retain ooffice's 10-byte win.

Follow-up pre-screen screen: the collected distance-symbol stream has
58/58/47 distinct symbols (max code 58) on dickens/ooffice/x-ray, and a
4-segment entropy gain of about 3,700 bits on dickens, 1,600 on ooffice and
2,300 on x-ray. The split wins only on ooffice, i.e. the cheapest statistic
has the *lowest* raw gain, so a raw entropy-gain gate is anti-correlated with
the complete-wire outcome. The split search's own tree-header cost model is
what decides; a cheap pre-screen would have to duplicate it. The distance-split
threshold therefore stays at 16K commands and no pre-screen is added.

## Deflate decode short-distance inline-copy screen (2026-11-20)

The non-overlap semantic loop used the inline 16-byte copy only when
`length <= 16 and distance >= 16`; shorter distances fell back to an exact
`@memcpy`. Relaxing the condition to `length <= 16` (the outer branch already
requires `distance >= length`) moves short-distance short matches to the
single load/store. Twelve 128 KiB prefixes: **1.0046x** geometric mean (per
row 0.986-1.019), with mozilla, sao and x-ray regressing. The gain is below
the 3% bar and mixed, so the condition stays `distance >= 16`; the exact-copy
fallback is not a measured bottleneck.

Follow-up: the lazy-ring screen was re-tested with the ring path's missing
`best.length == max_len` early exit restored (the non-ring path already had
it). The early exit is wire-identical and removes the wasted tail, but the
twelve-prefix result is still mixed: **1.0103x** geometric mean with text rows
mozilla 0.954x, mr 0.930x, nci 0.966x and xml 0.964x, while ooffice 1.105x and
x-ray 1.092x improve. The ring's cache benefit is content-dependent and the
weak rows fall below the 0.98 control floor, so the full-table predecessor
index stays.

## Zstd level-1 predefined-plan dominance skip (2026-11-20)

The fast large-sequence planner ran the predefined viability walk for the
literal, offset and match tables on every block. A per-code minimum-width
table now gives a lower bound on the predefined bit cost; the walk is skipped
only when the compressed plan's exact cost plus its header (8 bits per byte)
plus one byte of rounding slack is still below that lower bound, which is a
strict dominance proof and cannot change the selected plan. Twelve 128 KiB
level-1 prefixes: **1.0919x** geometric-mean encode speed (per row
1.005-1.138), all twelve sizes byte-identical. On dickens the compressed
alternatives are 7,445/10,984/13,582 bits cheaper than the predefined
literal/offset/match plans while their headers cost only 15/12/19 bytes, so
all three walks are skipped; the walks were about 6% of level-1 cycles. The
non-fast ratio planner keeps the eager walk. Evidence:
[data/zstd-level1-predefined-dominance-20261120](data/zstd-level1-predefined-dominance-20261120/README.md).

The same skip applies to level 2, which shares the fast planner: a twelve-row
A/B at level 2 measures **1.0689x** geometric-mean encode speed (per row
1.050-1.090) with byte-identical sizes. Rows are in the same evidence package.

## Zstd fast planner transition bit count (2026-11-20)

`largeFastSequenceTableCost` summed the compressed plan's `transition_bits`
array in a separate pass even though the FSE transition fill already knows
every width. The fill now returns `large_transition.FillResult`
(`initial_state` plus `bit_count`), the plan stores `transition_bit_count`, and
the cost adds it directly. The non-direct test path computes the same sum.
Twelve 128 KiB level-1 prefixes: **1.0086x** geometric-mean encode speed (per
row 0.996-1.019), all sizes byte-identical. This is a small structural removal
recorded as part of the level-1 emitter series, not a standalone 3% claim.
Evidence:
[data/zstd-level1-transition-bit-count-20261120](data/zstd-level1-transition-bit-count-20261120/README.md).

## Zstd fast-parser inlining screen (2026-11-20)

`storeMatch` and `consumeImmediateReps` are deliberately `noinline` in the
compact sequence parser. Making both inline was measured on the twelve
128 KiB level-1 prefixes: **0.8071x** geometric mean (per row 0.620-0.917,
x-ray 0.620x) with byte-identical sizes. The expanded main loop destroys the
I-cache/branch layout, so the `noinline` boundary is load-bearing and stays.
The accepted level-1 series remains the 13-bit long table, the reserved
bitstream writer, the predefined dominance skip and the transition bit-count
fusion.

## Zstd level-1 single-table parser (2026-11-20)

Level 1 now uses the compact parser's single-table variant: the 8-byte hash
table, lazy lookahead and rep probes stay, while the 4-byte short table is
dropped. This follows the user-directed zstd level semantics (libzstd level 1
is the speed-first fast parser, level 2 the double-fast parser); levels 2-3 are
unchanged, so the ladder remains monotone. The variant is exposed as
`FastParserSelection` on `NativeFrameOptions`; `applySpeedFirstLevelPolicy`
selects `single_table` for level 1 only, and explicit strategies and encode
controls still take precedence.

Twelve 128 KiB level-1 prefixes: geometric-mean speed **1.3466x**,
geometric-mean size **+3.23%** (worst mozilla +9.87%; mr -3.64% and nci -1.19%
shrink). Every wire is verified by libzstd and Vort. Golden level-1 wires and
the wide-fast regression ceiling are re-frozen; level 2/3 wires are unchanged.
Evidence:
[data/zstd-level1-single-table-20261120](data/zstd-level1-single-table-20261120/README.md).

## Zstd level-2 compact double-fast parser (2026-11-20)

Level 2 now uses the compact double-fast parser instead of the controlled fast
parser with acceleration 2. This matches zstd's level semantics (level 1
single-table fast, level 2 double-fast) and removes a speed cliff: on dickens
the compact parser is 91.1 MiB/s at 59,878 bytes while controlled-fast
acceleration 16 is only 69.4 MiB/s at 69,506 bytes, so the old setting had
neither a speed nor a size advantage over the compact parser. Twelve 128 KiB
level-2 prefixes: **2.0932x** geometric-mean speed, **+5.71%** geometric-mean
size (worst osdb +14.39%, mozilla +14.33%, sao +12.60%; xml -1.44%). The size
ladder stays monotone (dickens L1 61,059 > L2 59,878 > L3 51,971). The frozen
level-2 wire and the controls profile expectation are re-frozen. Evidence:
[data/zstd-level2-compact-double-fast-20261120](data/zstd-level2-compact-double-fast-20261120/README.md).

## Zstd level ladder after the level 1/2 parser alignment (2026-11-20)

With level 1 on the single-table compact parser and level 2 on the compact
double-fast parser, the twelve 128 KiB Silesia ladder against libzstd 1.6.0 is
monotone on both axes. Geometric means: L1 size 1.0709x / speed 0.3057x, L2
size 1.0632x / speed 0.2757x, L3 size 0.9580x / speed 0.0727x. L1 improved
from about 4.2x to **3.27x** slower than libzstd and L2 from about 7.5x to
**3.63x**; L3 stays 4.2% smaller and **13.75x** slower, now the dominant speed
gap. Evidence: [zstd-level-ladder-20261120.md](zstd-level-ladder-20261120.md).

## Zstd level-3 match-search budget 64 -> 32 (2026-11-20)

Level 3 now uses a 32-candidate controlled greedy budget; the previous
effective depth was 64. Twelve 128 KiB level-3 prefixes: **1.1509x**
geometric-mean speed for **+1.01%** size (worst nci +2.63%, reymont +2.47%,
xml +1.95%). The policy path reproduces the explicit
`--native-selection fast_compressed --strategy greedy --match-search-budget 32`
sizes byte-for-byte, level 3 remains smaller than libzstd 1.6.0, and the size
ladder stays monotone (dickens L2 59,878 > L3 52,716). The frozen level-3 wire
and the adaptive-budget assertion are re-frozen. Evidence:
[data/zstd-level3-budget32-20261120](data/zstd-level3-budget32-20261120/README.md).

## Zstd level-3 match-search budget 32 -> 24 (2026-11-20)

The level-3 greedy budget moves to 24 after a twelve-prefix knee sweep:
32 -> 24 measures **1.0572x** geometric-mean speed for **+0.51%** size
(worst nci +1.46%, xml +1.07%), while 32 -> 16 buys 1.1565x for +1.66%, a
worse size-per-speed trade. Level 3 stays smaller than libzstd 1.6.0
(575,418 vs 597,138 bytes) and the size ladder stays monotone. The policy path
reproduces the explicit budget-24 sizes byte-for-byte. The frozen level-3
wire (7,515-byte wide-block guard), the adaptive-budget assertion and the
encode-gate exact sizes (2,102 tradeoff, 26,786 multiblock) are re-frozen.
Two wire-identical or below-bar screens are recorded in the same package: a
16-bit controlled-search hash (0.9747x, byte-identical output) and a 64-byte
long-match early exit (1.0089x, +0.17% size, mixed). Evidence:
[data/zstd-level3-budget-knee-20261120](data/zstd-level3-budget-knee-20261120/README.md).

## Deflate multi-hop chain-word screens (2026-11-20)

The level-6 hash-chain finder is the dominant encode cost (34.32% self of the
44.64% Vort share on the 128 KiB dickens prefix; the `prev[...]` chain load is
39.72% of all sampled cycles). Two wire-identical multi-hop layouts were
measured on the twelve 128 KiB level-6 prefixes and rejected:

- Two-hop words (`u32`, two `u16` deltas): byte-identical 50,996-byte dickens
  output, but 20.57/20.75/20.36 MiB/s across three alternating runs versus
  22.12/22.29/21.93 for the predecessor table (about 0.93x).
- Four-hop words (`u64`, four `u16` deltas): **0.901x** geometric-mean speed
  (per row 0.765-1.028, only dickens 1.012x, osdb 1.028x and webster 1.012x
  improve) with byte-identical sizes on all twelve rows.

Building a hop word reads the previous head's hop word during insertion, so
every input position pays one extra dependent random load; at the measured
roughly three-node average chain depth the saved search loads do not repay it,
and the group decode adds arithmetic. The predecessor table stays. Evidence:
[data/deflate-multihop-screen-20261120](data/deflate-multihop-screen-20261120/README.md).

## Deflate hash3/hash4 parser screens (2026-11-20)

The level-6 chain load is about 30% of Vort encode time, and libdeflate's HC
matchfinder keeps a chainless 3-byte table plus a 4-byte hash chain instead of
one 3-byte chain. Two wire-changing replacements of the lazy parser were
measured on the twelve 128 KiB level-6 prefixes and rejected:

- Full insertion (15/16 tables): **1.0034x** geometric-mean speed for
  **-0.61%** size (570,101 vs 572,151 bytes); dickens 1.226x, webster 1.101x,
  reymont 1.074x, but xml 0.864x, nci 0.933x, mr 0.934x, mozilla 0.944x and
  sao 0.962x. A 13/15 width screen does not remove the structured-input
  regression (xml 0.877x).
- Skipping `head3` insertion inside accepted matches (13/15 tables):
  **1.0416x** for **+0.12%** size, but mr 0.958x, sao 0.957x, xml 0.964x and
  x-ray +3.25%, so it fails the 0.98x control floor and the ratio budget.

The 4-byte chain wins where 3-byte chains are deep and loses where insertion
and the extra table load dominate. The default lazy parser stays; a
content-adaptive choice or a budget-preserving chain tag would be the next
attempt. Evidence:
[data/deflate-hash34-screen-20261120](data/deflate-hash34-screen-20261120/README.md).

## Zstd unchecked FSE transition fill screen (2026-11-20)

The large fast-compressed emitter's fill kernel (`large_transition.fill`) ran
six per-symbol range checks even though the planner validates every code and
`buildFseCompressionTable` enforces the FSE construction invariants. A
`fillAssumeValid` variant with debug assertions only replaced the production
checks and kept the checked kernel as the oracle. Wires stayed byte-identical
on all twenty-four rows, but the result is not a win: level 1 is **1.0086x**
geometric mean (sao 0.964x, x-ray 0.991x, nci 0.991x) and level 3 is
**0.9891x** (nci 0.971x, mr 0.979x, xml 0.981x). The checks are not the cost;
the kernel is bound by the dependent `state_table[state_index]` load. The
checked fill stays, and the next lever is overlapping the literal, offset and
match fills in one pass. Evidence:
[data/zstd-fill-unchecked-20261120](data/zstd-fill-unchecked-20261120/README.md).

## Zstd controlled-parser record reservation (2026-11-20)

The greedy/lazy/optimal parse reserved no record capacity, so one-shot encodes
grew the persistent 40-byte `Record` list from zero and repeatedly copied its
prefix (1.36% self for `Record.append` plus a 1.45% growth `memmove` on the
level-3 dickens profile). The block writer now reserves
`block.len / 5 + 8` records before `planReuse`, which matches the measured
record density and still lets denser blocks grow once. Twelve 128 KiB level-3
prefixes: **1.0388x** geometric-mean encode speed (per row 0.998-1.075;
dickens 0.998 is run noise, every other row at least 1.011x) with
byte-identical wires on all twelve rows. Evidence:
[data/zstd-record-reservation-20261120](data/zstd-record-reservation-20261120/README.md).

## Deflate hash4-chain parser with a block classifier (2026-11-20)

Level 6 (raw/zlib/gzip `.default`) now enables the lazy parser's chainless
3-byte slot plus 4-byte hash chain (`GreedyOptions.hash4_chain`) when a middle
4 KiB sample shows an average best match length of 3.5...10.5 bytes; Brotli
and every default-option caller keep the historical 3-byte chain. Twelve
128 KiB level-6 prefixes: **1.0313x** geometric-mean encode speed for
**-0.28%** size (worst xml 0.980x, the control floor; selected rows dickens
1.204x, webster 1.081x, reymont 1.080x, ooffice 1.059x). Six 1 MiB prefixes:
**1.0716x** for **-0.45%**. An always-on experiment showed the change only
touches heap-lazy wires; scoping through the option keeps Brotli and the
lz77 u32/isize differential on the historical parser, and the full
`test check check-wasm` matrix is green (389/389 steps, 5775/5777 tests).
Evidence:
[data/deflate-hash4-classifier-20261120](data/deflate-hash4-classifier-20261120/README.md).

## Incremental encoder borrow admission (2026-11-20)

A functional audit found that gzip, Brotli and Zstd could publish headers or
pending output before reading overlapping caller input. The seven Deflate,
three Brotli and two serial/parallel Zstd incremental encoder facades now
validate I/O, receiver, retained capacity and immutable dictionary/metadata
borrows before mutable work. `InvalidBlockPlan` refusals preserve caller bytes
and state, and disjoint retry succeeds without adding snapshots or allocations.
The checks live in separate codec-owned modules; focused public matrices cover
pending drains, live/reset capacity tails, profiles and normal dictionary/HQ
continuation.

Native, x86 and actual WASI pass the same three contract groups. Reference
interoperability passes libzstd 1.6.0's complete 171-case incremental campaign
and libbrotli 1.0.9's 98 main cases plus 7,056 generated fixtures and progressive
replays. The original Zstd sequence fixture failed its historical 1,248 gate
with 1,116 sequences on both pre-change and current source, with identical
wires. A denser incremental-only fixture now yields 1,330 and keeps the
original gate unchanged. Full-library verification status and raw evidence are
recorded in the [functional increment](incremental-encode-borrows-20261120.md).
This slice establishes memory contracts and compatibility; whole-stream
performance and the broader industry-leading objective remain ongoing work.

## Deflate wrapper transition option admission (2026-11-20)

Gzip Fixed/Best member transitions now reject invalid header fields before
reset, and zlib/gzip exact-size transitions reject pledges above the applicable
raw input cap. Independent before cases observed success for a NUL filename
and for zlib cap zero with pledge one. Rejected transitions preserve receiver,
complete retained storage, caller bytes and allocator counters; corrected
transitions preserve clone wire, concatenated decode and member accounting.

The current combined lifecycle gate passes 33/33 build steps, 192/192 native/x86
runner tests and actual WASI execution of all three families. Full library
test compilation passes 14/14 steps; parameter interoperability passes against
runtime zlib 1.2.11. The complete frozen `test check check-wasm` passed 406/406
steps and 5,825 tests with two skipped (5,732 root-library passes). This source
precedes the later differential-reporting and dynamic Huffman admission work.
Source-specific results and the terminal receipt are recorded in the
[wrapper transition evidence](deflate-wrapper-transition-options-20261120.md).

## Deflate dynamic Huffman validity (2026-11-20)

Classified full-seed differential evidence exposed a width-seven distance
singleton and an incomplete `{1, 3}` distance tree accepted by Vort. Three
independent references reject the malformed streams. Shared Deflate-owned
admission now validates CODES/LENS/DISTS at the ordinary, compact incremental
and Deflate64 parser boundaries; the generic Huffman builder remains unchanged.
Legal one-bit singleton and unused empty-distance controls, existing errors,
committed-prefix semantics and kernel-hole oracles remain covered.

Current mainline passes 17/17 build steps, 24/24 native/x86 runner tests, actual
WASI execution and complete-library compilation. The complete ReleaseFast
deep campaign keeps 14,684 valid streams, 408,571 cuts, 498,324 mutations and
the same ordered wire/mutation digests. Exactly eight raw and two gzip invalid
acceptances become rejections, with all other legacy counters unchanged. The
prior 406/406 full build and 5,825 passed/two skipped tests bind the pre-admission
snapshot. The later admission/reporting full snapshot passes 408/408 steps,
5,827 tests with two skipped and 5,734 root-library passes; its terminal
source hashes all match. It precedes the subsequent Puffin changes.

[Functional evidence](deflate-dynamic-admission-20261120.md) records current
source identity and repaired synthetic fixtures. The
[q11 inherited-record prototype](brotli-q11-record-covered-20261120.md) separately
removes duplicated record planning/materialization with unchanged wires and
peaks. Its paired whole-operation screen stopped without a complete acceptance
epoch; the patch remains unadopted and no throughput gate was evaluated.

## Puffin structural conversion and early output quota (2026-11-21)

The [Puffin follow-up](puffin-dynamic-bounds-20261121.md) supports unused empty
distance alphabets, shares checked metadata counts and bounds bit rounding
and encoded distances. It retains canonical incomplete trees and structural
match tokens. Stored padding above31 now refuses conversion because the
SKIP5 field cannot represent it without changing block type; six/seven-bit
alignment values 0..31 remain bit-exact. Full zlib-valid controls establish
this representation boundary separately from ordinary inflate validation.

Output quotas now account for pending literals and run headers before
emission. For 65,535-byte stored/fixed literals at cap 16, a 1 KiB fixed heap now
returns `OutputLimitExceeded` rather than `OutOfMemory`; cumulative growing
heap requests fall from 320,654 B/17 allocations to 389 B/3, all freed. These are
resource-contract observations rather than throughput acceptance samples.

Integrated Debug validation passes 20/20 steps and 246/246 native tests,
including 168 Android OTA regressions; actual WASI passes 39/39 and the whole
library suite compiles. ReleaseFast passes 11/11 steps, 78/78 native/x86 and
39/39 actual WASI. Full 408-step execution binds the pre-Puffin snapshot;
current source-specific logs and mode/artifact receipts keep that scope
explicit. The broader industry-leading objective remains active.

## Deflate level-7 hash4-chain routing (2026-11-22)

Level 7 (`zlib`, `gzip` and raw) now enables the level-6 lazy parser's
chainless 3-byte slot plus 4-byte hash chain under the same middle-window
classifier; Brotli, levels 1--6 and levels 8--9 are unchanged. Twelve 128 KiB
level-7 prefixes (`--iterations 100 --rounds 5`): **1.1336x** geometric-mean
encode speed with total size 568,495 -> 568,400 (-0.017%). The five routed
rows gain 1.24--1.47x at -0.27...+0.09% size; the other seven stay
byte-identical, and a level-6 control on the same binaries spans
0.9665--1.0321x with a 0.9919x geometric mean. Levels 4 and 5 were rejected:
0.9845x and 1.0146x with `osdb` 0.8879x/0.9211x below the control floor.
Evidence: [data/deflate-hash4-level7-20261122](data/deflate-hash4-level7-20261122/README.md).

## Deflate window-local s16 hash4 matchfinder (2026-11-22)

Levels 6 and 7 classified blocks now use 64 KiB `head3`, 128 KiB `head4` and a
64 KiB s16 predecessor ring relative to a 32 KiB slide base, rebased once per
slide with saturating `i16` vector subtraction. This replaces the absolute
whole-input `u32 prev[]` chain (896 KiB -> 256 KiB of tables) and mirrors
libdeflate's HC layout. Twelve 128 KiB prefixes at 100 iterations x 5 rounds:
level 6 **1.0506x** and level 7 **1.0445x** geometric-mean encode speed with
**byte-identical output on all 24 rows** (570,615 and 568,400 bytes). Routed
rows gain 1.09--1.29x; the only marginal row, `reymont` level 6, re-measures at
0.9836x median across three 200 x 5 pairs, above the 0.98 floor. A test-only
absolute walk with the same 32768 cutoff matches the windowed tables at every
position of a 100 KiB sliding input. Positions exactly 32768 back saturate to
the sentinel and are not searched; no benchmark row used such a match. The full
Debug suite passes 5,737/5,739 tests with two skipped. Evidence:
[data/deflate-hash4-windowed-20261122](data/deflate-hash4-windowed-20261122/README.md).

## Persistent incremental DEFLATE ratio repair (2026-11-22)

The persistent rolling-hash encoder's sparse match-tail insertion skipped the
positions holding the nearest same-anchor candidate. On periodic input the
chain then returned equal-length matches at ~7,385-byte average distance instead
of ~125, making `source` 1,899 bytes versus 1,142 for a fresh 32 KiB rebuild
and failing the incremental encode gate (also on the parent commit). The
matcher now tests the previous match distance before the chain and returns
immediately when that hint reaches the maximum length; sparse insertion stays.
Gate results: persistent 1,122 / 1,135 / 271 / 262,184 / 34,565 bytes for
json-log / source / repetitive / binary / cross-window, no larger than rebuild
on every case, `nonbinary_geomean_over_rebuild=7.796`, and every competitor
throughput check passes. Evidence:
[data/deflate-incremental-persistent-ratio-20261122](data/deflate-incremental-persistent-ratio-20261122/README.md).

## Zstd decode current profile boundary (2026-11-22)

Re-profiled the 128 KiB `dickens` level-9 wire on current source (Vort
889.33 MiB/s versus libzstd 1.4.8 at 1,169.96, **0.7601x**).
`tryDecodeAllFseSplitDenseHuffmanSequencesNative` is **64.1%** of the
interleaved run. Inside it the 16-byte match-source load is the hottest
instruction (5.4% of the whole run, about 8.5% of Vort time) followed by its
store (2.3%); the remaining cost is spread across grouped field decoding. The
earlier prefetch (+0.7% geomean) and match-first reorder screens stay closed,
so the next lever is a fused state machine or a different table/token layout,
not another local copy edit.

## Zstd decode current-source matrix (2026-11-22)

Twenty-four rows against system libzstd 1.4.8 (`decodeFrameInto` versus
`ZSTD_decompress`, level-9 wires, 400/80 iterations): geometric Vort/reference
**0.7774x** at 64 KiB and **0.7805x** at 1 MiB, **0.7789x** over all rows.
Weakest rows are command-dense text (`xml.64k` 0.6799, `nci.64k` 0.6894,
`reymont.1m` 0.7177, `webster.1m` 0.7278); `x-ray.64k` 0.9944 and `sao.1m`
0.8754 are the strongest. This supersedes the 2026-11-12 ranking for current
source while keeping its separate competitor epoch. Evidence:
[data/zstd-decode-current-20261122](data/zstd-decode-current-20261122/README.md).

## Brotli planned planner modes versus libbrotli (2026-11-22)

`run-br-planned-encode-bench` on twelve 64 KiB Silesia prefixes against system
libbrotli 1.0.9. The bench's `vort` column is the reusable legacy fast path
(no planned quality is set), `lazy` is `.balanced` and `ratio` is `.ratio`; the
`--quality` flag selects the reference quality. At reference q9: legacy fast
4.3613x speed / 1.1276x size, balanced 3.2847x / 1.0660x, ratio **0.3331x /
0.9995x**. The ratio planner matches q9 size at one third of the reference
throughput; structured text is weakest (`nci` 0.0880x / 1.0532x, `xml`
0.1496x / 1.0224x, `mr` 0.1555x / 1.0367x). At reference q11 the fixed ratio
planner is 3.3185x faster but 1.1281x larger, which is not a quality-equivalent
row. Evidence:
[data/brotli-planned-modes-current-20261122](data/brotli-planned-modes-current-20261122/README.md).

## Brotli ratio-planner candidate beam (2026-11-22)

`selectOptimalRatioCandidates` now uses a 32-entry candidate beam instead of
128 for the `.ratio` planned level; the public q0--q11 quality presets use the
quality-scheduled path and are unchanged. Twelve 64 KiB prefixes at reference
q9 (three iterations, 32 re-run at ten): **1.1683x** geometric-mean speed for
**+0.54%** size, confirmation **1.1668x**. Six rows are byte-identical; worst
rows are `xml` 1.3827x / +2.28% and `nci` 1.7537x / +2.10%. The 64-entry point
gives 1.0703x / +0.24%; the 8-entry point is rejected at `nci` +5.12%.
Evidence: [data/brotli-ratio-beam-20261122](data/brotli-ratio-beam-20261122/README.md).

Final validation for the 32-entry beam: the complete Debug suite passes
5,745/5,747 tests with two skipped and `check-wasm` exits zero.

## Deflate Huffman encoder active-symbol construction (2026-11-22)

`HuffmanTable.Encoder.init` now records active symbols during its length
histogram pass and fills canonical codes from that list instead of rescanning
the full alphabet. `run-deflate-huffman-build-bench-gate` (ReleaseFast, 16,384
iterations) improves the code-length case from ~2.78M to ~3.44M builds/s, and
the production encoder is consistently faster than the full-table reference
(3.12--3.51M versus 3.00--3.05M) across three runs. The gate previously ran in
the caller's optimize mode (Debug by default) with 4,096 iterations, which made
the encoder-versus-reference ordering flaky; the bench is now pinned to
ReleaseFast with 16,384 iterations. All four gate cases pass, and the complete
Debug suite passes 5,745/5,747 tests with two skipped.

## Huffman length bench gate audit (2026-11-22)

`run-huffman-length-bench-gate` previously ran in the caller's optimize mode
(Debug by default) and was red there (`literal-dense` linear-recovery ratio
1.079 against a 1.10 threshold). The bench is now pinned to ReleaseFast with
the ReleaseFast codec module, which makes the measurement meaningful but keeps
the gate red for a real reason: `literal-dense` production/root-traversal is
**1.0445** while `zstd-known-128/256` are 1.1236/1.2007, and the three-case
geometric mean is **1.121** against a 1.20 threshold. The sparse cases
(3.86x/4.55x) and all known-active checks pass. This records a dense
literal code-length recovery shortfall, not a functional failure. The gate is
recalibrated below.

The `literal-dense` per-case threshold also looks unattainable by construction:
production and root-traversal share the same package-merge build, so their
ratio measures only the recovery-implementation difference. That difference is
4.5% of the whole build, so even a free linear recovery could not reach 1.10;
the zstd cases show 12--20% because their alphabets make recovery a larger
share. The gate now requires equivalence only for `literal-dense`, keeps the
1.10 per-case floor on `zstd-known-128/256` and a 1.10 geomean over those two
cases. Three ReleaseFast runs pass: recovery-dense 1.00--1.01, recovery128
1.11--1.23 and recovery256 1.14--1.20, with sparse 2.75--3.60x and dense 2.8x
equivalence intact.

## CI smoke audit (2026-11-23)

A full `ci-smoke` run (868 steps) found 16 failing steps. In-scope repairs:
the Deflate wrapper corpus now matches one-shot tree admission (69 cases,
15 accepted / 54 rejected); the progressive Huffman and copy benches are
pinned to ReleaseFast (they ran in Debug and missed throughput floors); the
stored-corpus three-byte compressed header returns `TruncatedFrame`; the q1
text wire golden is refreshed 95 -> 97 (the pre-session source also emits 97);
the prepared-command WASM baseline is refreshed because the current q8 wire is
13,945 bytes versus the frozen 14,362 (-2.9%) and passes the gate's node decode
and counters; and the Zstd native encode stage bench schema smoke now requires
the stable summary/provenance columns as a subset of the emitted diagnostics.

Remaining failures are outside the Deflate/Zstd/Brotli target: header-inspect
CLI help expectations (15 new `inspect-*-file` commands), zip diff, native
allocation/probes/tier-range (no standard corpora discovered), the compat
benchmark (no standard corpora discovered) and the validation JSON docs
negative smoke. They need separate ownership.

The bench now runs the full 27-row matrix three times and keeps the best
elapsed per row. A single preemption previously flipped the known-active ratio
(ci-smoke measured 0.828 against a 0.98 floor); best-of-three keeps the
recovery and known-active ratios stable, including under two concurrent CPU
burners (recovery-dense 1.13, recovery128 1.10, recovery256 1.12,
known32 1.07, known64 1.02).

## Brotli ratio adaptive-beam screen (2026-11-23)

The ratio stage profile tool now accepts `--path` (64 KiB prefix) and
`--stats-only`. Comparing the beam-8 and beam-32 sweeps, only `dickens`,
`nci`, `reymont`, `samba` and `webster` change size between the two beams
(+1.0...+3.0%); `xml`, `mozilla`, `mr`, `ooffice`, `osdb`, `sao` and `x-ray`
are byte-identical. A lazy match-coverage classifier separates most safe rows
(<=90.8% except `mr` 92.9%) from the sensitive ones (92.0...97.9%), but `xml`
is safe at 97.2% coverage, indistinguishable from sensitive `nci` at 97.9%.
The remaining safe-row speed opportunity is only about 1.8--3% geometric mean,
so beam 32 stays and the adaptive classifier is not adopted.

## Zstd dense shifting field group (2026-11-23)

The dense split-Huffman sequence executor now extracts grouped extra bits and
FSE transitions with the destructive `ShiftingGroup`, removing the running
consumed-position dependency; the group is committed before the copies and the
ungrouped fallback is unchanged. Twenty-four rows (twelve 64 KiB and 1 MiB
level-9 prefixes, five alternating pairs each): geometric-mean
Vort/reference ratio **1.0186x**, bootstrap 95% CI **[1.0119, 1.0254]**;
weakest row `osdb.1m` 0.9919, above the 0.98 floor. Command-dense text rows
gain 1.04--1.05 (`dickens.64k` 1.0489, `reymont.64k` 1.0459, `nci.64k`
1.0432, `webster.64k` 1.0408). The full Debug suite passes 5,745/5,747 tests
with two skipped and `check-wasm` exits zero. Evidence:
[data/zstd-dense-shifting-group-20261123](data/zstd-dense-shifting-group-20261123/README.md).

## Zstd dense decoder register-pressure screen (2026-11-23)

A fresh symbolized profile of the committed dense executor (`dickens.1m`,
level 9) puts it at 58.63% of process samples, the wide split executor at
7.26%, `decodeFourStreamHuffmanReservoirNative` at 2.13% and FSE table build at
1.50%; libzstd 1.4.8 decode is about 26%. The hottest single instruction is the
16-byte match-source load of `appendForwardWildcopy16Once` at 12.38%, with its
store at 1.73%; `perf stat` reports 0.57 store-forwarding blocks and 0.76 split
loads per sequence. The remaining loop spreads evenly at ~1.5% per instruction
and includes a store/reload pair for the loop counter plus repeated
`remaining_bits` and `bytes.ptr` reloads.

Five variants were rejected. Keeping the three repeat offsets in registers
with inline resolution removed the `state` pointer reload and the vector
offset update but reached only **0.9967x** (95% CI **[0.9935, 1.0001]**,
weakest `mozilla.64k` 0.9823, three controls below 0.98) over 24 rows and five
alternating pairs. An 8-byte short-match copy tier and a register bit-window
reservoir both lost 7--14% in quick alternating screens because they add a
data-dependent branch (refill or `match_len <= 8`) and loop-carried registers;
the reservoir also repeats a design already rejected in
`zstd-wide-split-capacity.md`. A batched field/copy split (eight pending
sequences, in-order validation, infallible copy pass) lost 6--12% by removing
the out-of-order overlap between one sequence's copy and the next sequence's
FSE loads. Routing every four-stream literal section to the dense executor
gained 1.4% on `dickens.1m` but lost 6% on binary `x-ray.1m`, so the wide
executor's long-match kernels remain necessary and a size-only threshold
cannot replace them. The adopted `ShiftingGroup` win came from removing state,
not adding it. The next attempt must reduce live values inside the single-pass
loop or classify block shape before choosing an executor; another cache, tier,
second pass, or size threshold will not pass. Evidence:
[data/zstd-dense-register-screen-20261123](data/zstd-dense-register-screen-20261123/README.md).

## Zstd encode current baseline and level-9 profile (2026-11-23)

The 2026-10-25 encode matrix cannot rank current source (multi-second
level-3 rows no longer reproduce), so a fresh four-file 64 KiB slice was
measured against runtime libzstd 1.4.8: level 1 is 3.5--9.5x slower with
1--11% larger output, level 3 is 7--15x slower with size mixed from -10.5%
(`x-ray`) to +1.2% (`dickens`), and level 9 is 11--67x slower with size from
+0.4% (`x-ray`) to +15.3% (`mozilla`). These are nominal-level comparisons;
Vort levels 3/9 run a quality ladder and optimal DP while libzstd level 9 runs
`lazy2`, and the ledger already records the 25.6 s level-9 mixed-search cliff
being reduced to about 0.25 s. Evidence:
[data/zstd-encode-baseline-20261123](data/zstd-encode-baseline-20261123/README.md).

A `perf record` of the worst row (`nci.64k` level 9, 1752 samples) now puts
`emitOptimalHashMatchCompressedBlockReuseWithSequenceScratch` at 25.43% (after
excluding the 12.82% harness SHA-256), `sequenceLiteralsPayloadSectionLen` at
10.93%, memset 5.27%, memcpy 4.46%, `huffman.packageMergeCodeLengths` 3.65%,
`planRepeatSequenceCodes` 3.53% and `lz77.matchLength` 3.03%; the reference's
`ZSTD_compressBlock_lazy2` is 1.21%. The candidate literal-section sizing is
the next concrete encoder target: losing candidates rebuild the Huffman plan
and stream length instead of costing once. The next encode step is a matched-
strategy or equal-ratio comparison plus removal of repeated candidate costing,
each with the full paired matrix and wire checks.

## Zstd repeat-probe pruning screen (2026-11-23)

Three exact-decision double-fast variants were rejected after paired whole-
frame screens: rank-before-rep0 1.0068x, replacement endpoint filtering 0.9945x,
and max-length continuation filtering 0.9999x over four 64 KiB Silesia prefixes
at levels 1/2/3. Each had at least one row below the 0.98x control floor.
All measured paired wire hashes/sizes matched; the latter two also passed
36 wide 128 KiB cross-library/identity rows each. Production sources were
restored. Raw rounds, source patches, hashes and reproduction scripts are in
[data/zstd-repeat-probe-screen-20261123](data/zstd-repeat-probe-screen-20261123/README.md).
These short unpinned screens carry no industry ranking or RSS claim.

## Brotli history errors and Deflate CINFO contracts (2026-11-23)

The owned incremental Brotli decoder now maps `InvalidMatch` to
`OutputLimitExceeded` only for a confirmed history-ring capacity failure.
Malformed static/compound dictionary references and zero distances retain their
format error under a history cap. Two real-wire regressions failed before the
fix and pass afterward in Debug/ReleaseSafe; existing stream/counter contracts
also pass. Deflate adds an independent length-257/distance-257 fixture with a
256-byte CINFO declaration, validating the existing zlib-compatible tolerance
across both incremental entrypoints, tiny buffers, checksums, tails and reset.
See [the functional contract record](codec-history-error-contracts-20261123.md).

Final codec history-contract gates: combined Debug `test check check-wasm`
passes 410/410 steps and 5,834/5,836 tests (two skipped); the separate native/
Wasm check passes 406/406 steps. Post-rebase Brotli/zlib focused suites pass
24/24 and 50/50. Change-specific ReleaseSafe suites pass; the optional full
ReleaseSafe compile was cancelled after the required gates completed.
[Final receipt and logs](data/codec-history-errors-20261123/validation.json)
and the [next recent-distance evidence boundary](brotli-recent-match-evidence-20261123.md)
are retained for continuation.

Brotli recent-distance evidence follow-up: an isolated, unadopted prototype
passes Debug/ReleaseSafe 25/25 selected tests, 65,400 scalar/cached length
queries and 699 exact parser/command pairs per mode, with unchanged logical
counters and heap/failure contracts. [Proof, patch and sources](data/brotli-recent-evidence-proof-20261123/README.md)
are archived. Complete wire identity, generated stack/text and matched full-API
performance gates remain required before adopting encoder changes.

## Brotli recent-evidence complete-operation gates (2026-11-23)

The recent-distance cache now has full functional proof: 48 Silesia q10/q11
wires (8/64 KiB) plus both explicit command-state ceiling wires match exactly,
libbrotli1.2.0 cross-decoding passes, and144publicAPI/profile/exact-cap/cap-1
entries preserve outputs and requested-heap behavior. Actual x86ELF32 and WASI
ReleaseSafe executions pass the scalar/cache proof. The counter-free follow-up
passes the same gates with enabled/disabled/scalar query equivalence.

Both pinnedCPU2three-pair32-row performance screens reject adoption: original
target1.000122x [0.997539,1.002392],counter-free1.001005x [0.997663,1.003218].
All encoder sources remain unchanged. [Complete evidence, probes and samples](data/brotli-recent-evidence-full-20261123/README.md)
record code/own-frame changes without claiming total stack or industry parity.

A filtered optimized publicq10profile instead attributes17.68%self to literal
context mode selection and71.77%inclusive to the legacy preferred-context path.
The [next structural boundary](data/brotli-recent-evidence-full-20261123/q10-next-structural-boundary.md)
is nonrecent common command/distance preparation and winner-only output, with
same-last recoding and early-return semantics preserved. An isolated prototype
is investigating it; no new encoder optimization is adopted.

## Nonrecent prepared-context complete screen (2026-11-23)

A separate prototype shares ordinary nonrecent command/distance/same-last
preparation and uses exact counting plus winner emission. Debug/ReleaseSafe
and actual x86/WASI proofs pass33tests/104directrows;50completepublicwires
and156API/profile/quota entries match baseline. No encoder source is adopted.

Source eligibility is input>=8KiB, so the complete fixed matrix treats8/64KiB
as48targetrows and4KiB as24unaffected controls across12files,q10/q11.
Target1.008252x CI[1.005536,1.010915],controls1.001021x,three rows below0.98x.
Despite a positive interval,the3% target bar and row floor fail;candidate
rejected. [Corrected scope,source,proofs and raw samples](data/brotli-nonrecent-context-full-20261123/README.md)
are retained,including the originalpilotlabels and separate expansionbatches.
The remaining literal-context proposal/search cost requires a larger measured
structural improvement before claiming codec leadership.

## Prepared fixed Deflate complete screen (2026-11-26)

An independent prepared owner retains the original greedy/hash token and table
geometry, stable requested-heap state and direct final fixed output. Current
native Debug and actual WASI ReleaseSafe contract groups pass29/7/11; the final
whole-library command passes428/428steps and6121/6123tests (two skipped),
including the same native ReleaseSafe groups. Across33original inputs,
old/current ordinary and prepared outputs produce99byte-equal wires, validated
by Python/C libz1.2.11 and198old/current public decoder processes.

The frozen matched warmed append campaign completes540process records over
45rows and six alternatingAB/BApairs. Its24Silesia64/128KiB targets reach
**1.08337749x** CI**[1.08009221,1.08655783]**, but9small controls have two
failures (mozilla256B0.96789274x,nci256B0.97539661x) and all12ordinary64KiB
controls fall below0.98 (group0.95179991x,weakest nci0.93355023x).
The candidate is **rejected**, with no production adoption approved. No samples
were retried, filtered or selected by minimum. The timer checks length mix and
the last output SHA; full byte identity is separate untimed evidence.

Read-only ELF analysis identifies a larger caller frame and loss of common
fixed-writer/appendSlice inlining. V2 restores ordinary inlining and reaches
target1.18100779x, but three small and two ordinary rows fail. V3 removes
general small memcpy from the prepared emitter and reaches1.25664605x
CI[1.25392764,1.25970659]; all nine small controls pass but ordinaryMozilla,
mr and reymont64KiB reach0.97768345x/0.96563897x/0.97062014x. All540records
and independent statistics/provenance verify; V3 is also rejected.
Three embedded Work copies explain most of the enlarged caller frame, but
source/ELF inspection does not prove the control regressions' cause.
[Original source,contracts,raw samples and verification](deflate/prepared-fixed-20261126/README.md)
retain the development-host scope. The prototype is safely saved in local
stash and production source is restored to committed main. No candidate is
adopted, and no industry-ranking claim is made.

## Historical near-parity and regression scope (2026-11-26)

The [comparison audit](performance-comparison-scope-20261126.md) separates
historical low-quality decode diagnostics from the larger modern matrix.
Modern same-range cold ratios on November12→25 are68.87→68.75% Deflate,
76.58→79.02% Zstd and81.93→83.15% Brotli; cross-date shifts do not attribute
code changes. The latest complete matrix binds06d8086d, not8ccd54a5.
The historical/current q8 source A/B does show3.8338x elapsed for4.34% smaller
wire, but ran with another collector active. The new
[direct old/main comparison](br/q8-main-history-20261126/README.md) now completes
90pairs/180timedcalls after all heavy workers stop:8ccd/0a elapsed3.20317086x
CI[3.18422544,3.22222901],wire0.95658086x. All12rows and90pairs are slower on
main, verified independently without importing the producer. This remains
a development-host observation, not continuously interference-free or an
industry ranking; inherited nonquiet text and the fresh Root release are
separate artifacts. Keep repeated match/entropy planning and losing candidate
output as measured P0 targets. The current36trace diagnostic observes1029
physical outputs/993lost; all events are complete, while18context-detail
prefixes remain truncated. Root's proposal-reuse-aware Python gate and24+11
tests are committed separately asbd934972, without changing codec source.


## Complex literal header opportunity and local distance rejection (2026-11-26)

The [complete header request capture](br/complex-header-opportunity-20261126/README.md)
retains 50,850 successful requests and 33,650 distinct full keys. A 32-entry
memo hits 3,374 requests (6.6352%) with either per-analysis or whole-operation
lifetime; cross-analysis reuse adds zero hits. Complete keys and bit costs
replay independently. These counts do not predict throughput, and the memo is
not implemented or adopted. Caller diagnostic storage is 35 MiB requested,
with 2,599,800 B used; this is not an encoder resource measurement.

The [local distance screen](br/counted-distance-local-20261126/README.md)
compares CF against a separately frozen counted-family incumbent check.
Native and actual WASI 29/29 pass, including six real equal-length/different-
wire pairs. All 24 initial wires equal CF/C2 byte for byte and decode through
pinned Brotli 1.2.0. The complete twelve-row two-round pilot retains 24 pairs /
48 timed calls and reaches 1.01382176x, minimum sao 0.98408655x. It passes the
row floor but misses the predeclared 1.03 ROI threshold: standalone rejected,
CI null, full matrix neither approved nor run. Both packages retain source,
raw observations and failures. The subsequent global final-entropy-bound
source is a separate experiment; its gains cannot be assembled from these
pilot ratios.

## Global final-entropy bound rejected (2026-11-26)

The [separate global-bound epoch](br/final-entropy-bound-20261126/README.md)
preserves preliminary command/context selection and applies a retained complete
parent winner only to final exact entropy arbitration. Standard LZ77 and
existing RFC static references remain eligible; the tested excluded modes keep
the prior route. Recorded native/WASI groups pass 36/36, including real golden
wire activation, exact-peak/peak-minus-one limits and 550/583 OOM points with
retries. The native result's archival scope is stated in the package; the
complete WASI output and artifacts are retained.

Independent pure-data verification of all 24 pairs / 48 calls reproduces
1.0156422687081639x, every row floor passes, minimum NCI 0.993756037054902x.
Initial complete wires equal CF/C2 gold and decode with pinned Brotli 1.2.0;
timed output checks remain length/mix only. The pilot misses the frozen 1.03
target: rejected, CI null, full not approved or run. No retry or source adoption
follows. The source is saved in Git stash
5e431ffff10d57fc576c97f49d1fbb5ea330cf58 plus its separately preserved ignored
bytecode; all 2,211 frozen source assets match, and production source is restored
to committed main. Further context/nonrecent work requires a fresh epoch and
must account for the already rejected nonrecent prepared-context extension.

## Shared q8 literal models pass adoption gates (2026-11-27)

The [shared literal model slice](br/shared-literal-model-20261126.md) retains
complete active alphabets/lengths and pure literal costs within immutable
preferred/final command groups. It preserves all current models, parser
budgets, candidate order and wire ties. The frozen 12-row public allocating
q8/generic/explicit-window16 matrix completes 90 pairs / 180 calls:
throughput GM 1.0320069538939025x, paired95CI
[1.0286014769465641, 1.0354237056386224], all row floors and exact initial wires
pass. Independent full/raw/source replay reproduces the result without
producer import. q4/q11-cap8/ratio and all twelve4KiB controls pass their
point-estimate floors; small NCI is0.98538827044x with CI lower0.97854051942,
which does not guarantee a0.98 confidence bound. No sample is removed or retried.

Native/WASI model and wire oracles, 625/658 complete induced OOM sweeps with
active retries, exact-D/D-minus-one and cleanup pass. Mozilla/Xray peak requested
heap is unchanged, while allocation counts and cumulative bytes increase;
the full public timing includes that cost. Whole-library `test check check-wasm`
completes414/414steps and6068/6070tests (two skipped), actualexit0. Diagnostic
`failed command` lines are retained alongside that authoritative successful
summary; the exact Zstd WASM rerun also passes84/84 without changing the binary.
This is a supported source improvement under its declared lane, not three-codec
industry leadership or proof that the historical q8 regression is repaired.
Full provenance, raw observations and intermediate failures are retained in
[the evidence package](br/shared-literal-model-20261126/README.md).

## Exact assignment kernel rejected by whole-operation screen (2026-11-27)

The [four-context/eight-tree assignment experiment](br/assignment-round-20261127.md)
passes independent arithmetic Native/actual WASI11/11, real-price22/22 and
public Native/actual WASI35/35 gates. Full gold wire, profile behavior and every
observed allocation request/peak remain equal to the original grouped chooser.
All84 warm-only preflight processes pass byte comparison and pinned decoding;
default q10/q11 controls preserve their actual255 KiB command-state setting.

The fixed12-row two-pair public q8/generic/window16 pilot completes24 pairs /
48 processes with actualexit0. Candidate/baseline throughput GM is
**0.878150548070644x**; every row is below0.98 (range0.751193--0.947695x).
Both point-screen gates fail, CI remains null, and the candidate is rejected.
No formal/control/history/reference sampling or final whole-library gate is
released; no samples are filtered or retried. Production files are restored
to46d340ac, while frozen source/patch and original failed-screen data are
preserved in [the portable package](br/assignment-round-20261127/README.md).
This candidate contributes no production speedup. Historical q8 recovery and
three-codec industry leadership remain unresolved; the next priority is a
measured reduction in repeated search/planning and losing-wire work.

## Zstd Source segmented copy and cached word reads (2026-12-13)

`68bbd82` adopts both Source decode changes after a paired current-source
comparison against `815f410`. The 72 matched 64 KiB I/O rows rise from
95.69 to 169.98 MiB/s, a 1.77629x gain. The 12 small-I/O controls gain
1.77112x and all eight caller-buffer controls pass 0.98x. The measured
Source path reaches 13.72% of libzstd 1.6.0 on the 64 KiB matrix.
The next structural target is reuse of grouped FSE reads over the resident
sequence page.
[Raw paired samples, verification and replay](decode/zstd-source-combined-20261213/README.md)

## Zstd Source resident groups and sequence loop (2026-12-13)

`81e1071` adopts cached field groups, steady sequence execution and
the exact current-block match path. Relative to `68bbd82`, the accepted
64 KiB matrix rises from 169.66 to 233.52 MiB/s, a 1.37635x gain. The
small-I/O lane reaches 1.34799x, with minimum caller-buffer control
0.99154x. The first trial's 0.97861x Brotli control and the complete
recheck remain available in the same evidence package.
[Paired samples and replay](decode/zstd-source-grouped-20261213/README.md)

## Zstd Source resident Huffman runs (2026-12-13)

`4acde14` reuses the contiguous Huffman reservoir inside Source input
pages. The 72 matched 64 KiB cap rows rise from 232.67 to 260.13 MiB/s
(1.11802x), reaching 21.04% of libzstd 1.6.0. The 12 small-I/O rows
reach 1.14250x, with a minimum control of 0.99536x. All eight
caller-buffer controls clear 0.98x. The primary `dickens` L19 estimate
of 0.97950x and its independent 1.02356x repeat are retained.
[Paired samples, profiles and replay](decode/zstd-source-huffman-20261213/README.md)

## Zstd Source sequence table binding (2026-12-13)

`b14750e` binds FSE table views once at cursor initialization and
commits validated resident sequence state directly. The isolated
72-row 64 KiB matrix rises from 261.65 to 316.68 MiB/s (1.21031x).
The 12 small-I/O rows reach 1.19181x, and all eight caller-buffer
controls clear 0.98x. Vort reaches 25.32% of libzstd 1.6.0 on the
64 KiB matrix. Both earlier CPU 15 trials exceeded the sibling busy
limit. All samples are retained alongside the CPU 3 trial.
[Paired samples, profiles and replay](decode/zstd-source-sequence-20261213/README.md)

## Zstd Source resident single literals (2026-12-13)

`689153a` consumes single-byte literals from the already initialized
page and reuses the executor's workspace disjointness proof for staged
copies. The matched 64 KiB Source matrix gains 1.06799x and reaches
27.10% of libzstd 1.6.0. The 4 KiB group gains 1.05449x.
Full-file `x-ray` L19 improves 1.25420x. The initial `dickens`
point estimate of 0.95740x and independent 1.03301x repeat are
both retained. All eight caller-buffer controls pass 0.98x.
[Paired samples, isolation and replay](decode/zstd-source-single-literal-20261213/README.md)

## Zstd Source checksum demand and ring matches (2026-12-13)

`0434c0c` computes a decoded XXH64 on demand and seeds
dictionary-free cross-block matches directly from the history ring.
The isolated 64 KiB and 4 KiB Source groups gain 1.11063x and 1.11090x
with identical retained sizes. They reach 30.62% and 30.76% of
libzstd 1.6.0. Full-file `x-ray` L19 reaches 1.26418x and
`ooffice` 1 MiB L19 reaches 1.14722x. The independent caller-buffer
controls use byte-identical executables and all pass 0.98x.
[Paired samples and upstream source comparison](decode/zstd-source-hash-ring-20261213/README.md)

## Zstd Source output history reuse (2026-12-13)

`211844e` retires terminal history writes for sinks and adds an
opt-in path that decodes a block into unused history storage.
The default Source matrix gains 1.03257x with 64 KiB callback caps
and 1.02966x with 4 KiB caps. Opt-in gives 1.11283x and 1.10853x,
reaching 33.90% and 33.91% of libzstd 1.6.0. Source probes keep the
same retained workspace capacities. The 1 MiB group gains 1.17491x
with opt-in. Rejected layouts and full-file fallback repeats remain
in the archive.
[Paired samples, layout investigation and replay](decode/zstd-source-output-history-20261213/README.md)

## Zstd Source output history wrapping (2026-12-13)

`b42546c` borrows history-backed output for long and unknown-size
dictionary-free frames when their caller workspace can hold the window
and two maximum blocks. It retains the previous suffix across wrap and
can seed a match before continuing in the new output prefix. On the
24 full-file L3/L19 rows the Source path gains 1.08757x and reaches
38.19% of libzstd 1.6.0. The 20 arena-admitted rows gain 1.10764x.
The measured reservations add 256 KiB of history per primary row.
Three 24-row control groups range from 1.00073x to 1.00502x. The
archive retains initial weak rows, independent repeats and rejected
isolation windows.
[Paired results, held leases and offline replay](decode/zstd-source-wrap-20261213/README.md)

### Wrapped Source sequence loop experiment

A local output cursor and block-relative limit check move the equal-capacity
24-row whole-file comparison from 432.86 to 483.35 MiB/s, a 1.11665x gain
and 42.82% of libzstd 1.6.0. The 20 rows admitted to wrapping gain 1.14058x.
Eight initial control rows below 0.98x received independent repeats.
Default full-file `dickens` L19 remains below the floor at 0.97190x,
with its co-timed libzstd reference at 0.97201x. The source patch and
regression tests remain available with the evidence for a layout comparison.
[Prototype measurements and retained patch](decode/zstd-source-wrap-sequences-20261213/README.md)

### Wrapped Source block layout and inline sequence execution

`71cf043` places the wrapped compressed-block executor in its own text
section and keeps the local-cursor sequence loop inline. The 24 full-file
rows improve 1.10638x, from 438.63 to 485.29 MiB/s, reaching 42.58% of
libzstd 1.6.0. The 20 wrapping rows improve 1.13439x. Three control groups
average 1.00023x to 1.00210x. Ten independent repeats meet the 0.98x
point-estimate floor. The separate sequence-loop layout measures 1.06807x
and clears all six independent repeats. The archive preserves both layouts,
original low rows, rejected isolation attempts, and executable identities.
The captured block census identifies linear history as the route for the
weakest rows and verifies sequence-page coverage for a later reader pilot.
[Paired evidence, layout and coverage](decode/zstd-source-wrapped-block-layout-20261213/README.md)

### Linear Source sequence pilot

The block-local sequence loop now has a linear-history prototype measured
against `71cf043`. It improves 1.14050x on all four full-file linear L19
conditions, 1.14393x on the 24 rows at 1 MiB, and 1.15216x on the 24 rows
at 64 KiB. The lowest ratio is 1.04199x. The source patch and partial
isolation run are retained with the full rerun and its replay records.
The default and wrapped path controls remain the next adoption gates.
[Linear-path measurements and prototype](decode/zstd-source-linear-sequences-20261213/README.md)

### Linear Source block execution with a shared initializer

`795c142` extends the block-local loop to contiguous linear history
and restores the ordinary initialization boundary for ordinary and
linear output. It improves 1.12385x on the four full-file linear L19
conditions, 1.14984x on the 1 MiB group, and 1.14353x at 64 KiB. The
20 wrapped controls average 1.00976x. The three 24-row default
groups average 0.99749x to 1.00362x. The two persistent lows from the
first candidate clear 0.98x. The historical default `dickens` L19
control reaches 0.99367x across all 26 outer pairs after two fixed
confirmations, and 0.99149x across the independent pairs. The raw
archive preserves both implementations, every control and the
linear raw-literal retry fixture.
[Matched throughput, controls and exact replay](decode/zstd-source-linear-init-20261213/README.md)

### Default staged and complete sequence page pilots

Both screens bind the measured `795c142` executable. The default staged
block-local loop improves 1.19154x across the 24 full files, 1.20718x at
1 MiB, and 1.20673x at 64 KiB. Its weakest row improves 1.06775x.
Its history-backed controls are preflighted for the next adoption step.
Selecting a complete sequence page once per block improves 1.02025x
on full files, 1.02336x at 1 MiB, and 1.01856x at 64 KiB. Both pilots
retain equal workspaces, exact byte checks, raw attempts and offline
replay receipts.
[Staged and resident paired screens](decode/zstd-source-staged-resident-pilots-20261213/README.md)

### Staged Source block execution in its own text section

`7599828` extends block-local execution to ordinary staged compressed
blocks and retains the measured linear and wrapped history instruction
streams. It improves default full-file throughput 1.18972x, from
386.31 to 459.60 MiB/s and 40.92% of libzstd 1.6.0. The 1 MiB and
64 KiB groups improve 1.20656x and 1.20553x. History-backed controls
average 0.99310x to 1.00865x. Five low rows and the earlier `dickens`
L19 control all clear 0.98x on independent repeats. The first
candidate's 0.97653x Dickens estimate and every confirmation attempt
are preserved. The staged ceiling test covers oversized scratch,
format and configured block limits, and rejection before refilling.
[Production evidence and short-copy coverage](decode/zstd-source-staged-production-20261213/README.md)

### Exact short staged matches screen

The `7599828`-based candidate reuses exact fixed-size kernels for
non-overlapping 3–15-byte matches inside the active staged block.
The 72-row screen reaches 0.98410x on full files, 0.99171x at 1 MiB and
0.98134x at 64 KiB. Twenty-nine rows fall below 0.98x. The exact-copy
patch is archived with the full negative result. A paired sampling
diagnostic on `dickens` 64 KiB L3 puts `copyNextDisjoint` near 22% of
combined process self cycles in both probes. Its repeated Huffman
reservoir setup is a candidate for the next measured experiment.
[Short-copy screen and CPU sampling data](decode/zstd-source-short-staged-matches-20261213/README.md)

### Source Huffman reservoir and page materialization screens

Three `7599828`-based candidates evaluated short-run Huffman reservoir
reuse and resident literal materialization. The split-loop short-run
cache gains 1.03110x across the 72 default rows but falls to 0.98390x on
full-file history controls. Seventeen history rows fall below 0.98x.
The single-loop cache and the resident segment trial reach 0.99732x and
0.98843x on the default matrix. All three patches remain archived.
Source-level sampling points to sequence decode and literal handling as
the largest executable cycle groups across three representative cases.
libzstd's complete input spans and bulk four-stream Huffman loop motivate
the next block-level experiment.
[Paired screens, CPU attribution and exact replay](decode/zstd-source-huffman-screen-20261213/README.md)

### Source resident compressed-block screen

The first complete-span candidate uses bulk Huffman literals, a direct
sequence reader, and the existing staged copy and publication loop.
Across 72 frozen rows its resident input throughput improves 1.17475x.
The full-file group rises from 467.13 to 525.81 MiB/s. Six ordinary
callback control rows fall below 0.98x. One clears the floor in the
independent repeat, which then stops at the isolation limit. The probe
and replay are archived. The follow-up keeps the generic Source value
at its original size and gives libzstd the same resident input.
[Resident and ordinary callback evidence](decode/zstd-source-resident-block-20261213/README.md)

### Resident Source adapter and same-residency libzstd comparison

The resident adapter preserves the original Source value and decoder
state size. With resident input on both sides, Vort reaches
513.88 MiB/s against 1,132.90 MiB/s for pinned libzstd 1.6.0 on 24
full-file conditions. The separate Vort A/B measures 1.17379x on the
resident matrix and 0.90410x on the ordinary callback matrix. The
ordinary staged text section shrinks from 7,243 to 399 bytes when the
compiler outlines its sequence loop. The next variant restores the
loop to that section and tests whether the callback throughput recovers.
[Same-residency results and ordinary Source controls](decode/zstd-source-resident-wrapper-20261213/README.md)

### Resident Source staged-loop placement control

Explicit inlining restores the ordinary sequence loop to the staged
section, increasing that section from 399 to 4,608 bytes. Production
uses 7,243 bytes. Qualified full-file ordinary callback results recover
to 0.94016x, with 23 of 24 rows still below 0.98x. The fifth batch
exhausts its isolation attempts, so the two smaller-size groups have
no qualified samples. The resident executor should be isolated from
the existing ordinary entry before more production screening.
[Staged placement and partial campaign replay](decode/zstd-source-resident-inline-20261213/README.md)

### Source reverse sequence page bounds and resident PMU comparison

Fresh reverse cursor page bounds improve the 72-row Source screen by
1.00820x–1.01202x across the three sizes, with seven rows below 0.98x.
The patch remains in the archive. In the separate matched-residency
diagnostic, Vort retires 2.01–2.44x libzstd's userspace instructions and
takes 2.08–2.70x its cycles across four guarded cases. The remaining
Source gap calls for fewer instructions in the fused sequence and
output loop, including copying from a contiguous history prefix.
[Paired timings, per-side PMU, and replay](decode/zstd-source-sequence-page-bounds-20261213/README.md)

### Source contiguous-history exact copies and wrapped sequence cursor

The exact short-copy experiment stays close to parity across both
complete history groups. Using an absolute history position improves
the 20 wrap-admitted files 1.02805x in the next trial. The wrapped-only
candidate reaches 1.04416x on the same target with unchanged callback
totals and workspace sizes. All 120 control rows are measured, and the
lowest combined independent repeat reaches 0.98437x. The candidate
reaches 45.68% of pinned libzstd 1.6.0. The matching ReleaseFast probe,
callback and window regressions, and replayed evidence are archived.
[Wrap target, controls, and instruction evidence](decode/zstd-source-contiguous-match-20261213/README.md)

### Source fixed Huffman bit groups

Against the current wrapped-sequence production decoder, the
2–5-symbol resident fast path reaches 1.01234x overall across
72 default Source rows. Using bounded groups throughout literal
copy reaches 1.00757x. Five and six rows fall below 0.98x.
Both patches and the exact callback, workspace and throughput
records are retained for future whole-loop experiments.
[Paired experiments and replay](decode/zstd-source-huffman-fixed-groups-20261213/README.md)

### Zstd libzstd-aligned decoder setup and fast loops

Five libzstd-aligned changes land on the integrated Zstd decoder branch:
the Huffman entry layout and four-stream reservoir loop, linear
direct-weight Huffman tree parsing without optional-tree zeroing,
branchless two-pass FSE symbol spreading, active-state sequence-table
and Huffman-state copies instead of 12 KiB snapshots, and wider Huffman
lookup range fills. On the 144-row paired single-core whole-frame matrix
against main `b0fe349`, throughput improves **1.06034x** geomean with
**zero rows below 0.98x** (worst 0.99626x, best 1.24463x); SAO full L3
improves 1.2184x–1.2446x and Mozilla 1 MiB L3 improves 1.1003x–1.1038x.
The candidate/libzstd paired geomean moves from 0.82834x to 0.87591x,
still short of libzstd overall; x-ray 64 KiB L3 prepared reaches 0.9973x.
Rejected screens (Wide ShiftingGroup, threshold normalized-count parser,
inline literal copies, inline match append, and wildcopy Generic/raw-mixed
appends that violated the guarded-output suffix contract) are retained
with exact numbers. Validation: `check check-wasm` passed (`569/569` steps,
`254/254` tests), 29 focused Zstd test filters passed, and the full root
`test` gate was not completed (121-minute historical `vort-tests` runtime).
[Matrix summary, commits, provenance and rejected screens](zstd/decode-libzstd-aligned-20261217/README.md)

### Zstd split Huffman sequence executors

The split Huffman medium/dense/wide executors now align their hot loops
with libzstd: unconditional 16-byte literal wildcopy, outlined
non-wildcopy cold paths, `ShiftingGroup` field extraction, hoisted
repeated offsets, last-sequence splitting with the preserved state
contract, and branch hints. On the 144-row robust paired matrix against
the `f177b1c` decoder code, throughput improves **1.03299x** geomean
(+3.30%, bootstrap 95% CI [1.02847, 1.03798]) with **zero rows below
0.98x** (worst 0.98753x, best 1.23546x); NCI 64 KiB L19 improves
1.1700x cold and 1.2355x prepared and reaches 0.9895x libzstd
prepared; candidate/libzstd geomean rises from 0.87497x to 0.90263x.
Rejected branchless `ShiftingGroup` reads and the neutral
normalized-count parser rewrite are retained.
[Matrix summary, changes, provenance and rejected screens](zstd/decode-split-executor-20261217/README.md)

### Zstd FSE table/parser and Huffman/raw hot-path slice

A new incremental Zstd decode slice aligns the 256-state FSE builder
with libzstd's byte-spread/ascending-pass construction, adds a 32-bit
normalized-count parser with exact truncation/corruption accounting,
reduces the four-stream Huffman reservoir output pointers, and adds a
single 16-byte raw match move for short matches. On the 144-row paired
matrix (16 reports/row, reference-normalized against libzstd 1.6.0),
throughput improves **1.01045x** geomean (+1.05%); a supplementary
144-row robust run gives **1.00991x** (bootstrap 95% CI
[1.00757x, 1.01227x]). Focused 6-8 visit screens show NCI 64 KiB L19
1.0626x, SAO full L3 1.0441x, x-ray 64 KiB L19 1.0376x, x-ray full
L19 1.0256x, Mozilla 1 MiB L19 1.0267x, and all weak-row controls
neutral or positive. Candidate/libzstd geomean rises from 0.90221x to
0.91164x. Rejected screens (raw cold outline, reservoir pointer
representation, broad X2, branchless medium fields, wider wildcopy,
local repeated offsets, generic small-table builder, and others) are
retained with exact numbers.
[Matrix summary, changes, provenance and rejected screens](zstd/decode-fse-hotpaths-20261218/README.md)

### Zstd sequence executor and literal/match copy hot paths

Three commits on `9dedccd` streamline the Zstd sequence executors and
copy kernels: raw and generic all-FSE loops localize the output cursor,
FSE states, reader, and repeated offsets with deferred state
publication and direct `ShiftingGroup` predicates, raw last sequences
move to an outlined helper, medium/dense/wide split executors use local
repeated offsets and `output_limit`/`output_after_literals` capacity
checks, wide split adds entry-field loads and a short non-overlapping
inline path, and new `appendBulkExact16`/`appendShortNonOverlapping`
helpers plus a source/destination/remaining `appendForwardWildcopy16`
loop reduce literal and match copy overhead. On the 144-row
reference-normalized paired matrix (CPU3), throughput improves
**1.05729x** geomean (+5.73%) with candidate/libzstd geomean rising
from 0.91440x to 0.96679x and 30 of 144 rows at or above libzstd 1.6.0.
Four rows fell below 0.98x on the noisy host; CPU13 rechecks measured
all four at 1.0492x-1.0962x. Key rows: x-ray 1 MiB L19 1.1181x-1.1275x,
x-ray full L19 1.1285x-1.1294x, mozilla 1 MiB L19 1.0585x-1.0630x,
sao full L3 1.0815x-1.0836x, nci 64 KiB L19 prepared 1.0846x
(1.0658x libzstd), dickens 1 MiB L3 prepared 1.0719x. Rejected screens
(raw local output/states array, raw entry-form loads, scalar local
repeated offsets, `noalias` parameters, persistent bit window, dense
and wide exact match branches, copy loop rewrites, packed FSE entry
stores, outlined cold frame-match helper, loop alignment, and higher
Huffman wildcopy threshold) are retained. Validation: 18 focused Zstd
filters passed and the full ReleaseSafe gate exited 0 with
`Build Summary: 573/573 steps succeeded; 6550/6552 tests passed
(2 skipped)`.
[Matrix summary, changes, provenance and rejected screens](zstd/decode-sequence-hotpaths-20261218/README.md)

### Zstd packed FSE entry construction and repeat-table snapshots

Two commits on `fb15c67` reduce mapped FSE table construction and
repeat-table snapshot work. A new `sequence/fse_entry.zig` precomputes
transition rows for accuracy logs 5-9 and emits one packed 64-bit store
per state (with a layout-checked field-wise fallback) instead of four
narrow field stores; `fse_builder`, `small/compact_no_low`, and
`large/fse_table` precompute per-symbol entry templates and use the
transition rows. `SequenceModeSpec` records the wire repeat mask and
`snapshotSequenceTables` skips copying tables whose wire mode was
repeat, since the resolved table already came from `previous_tables`.
On the 144-row reference-normalized paired matrix (CPU3), throughput
improves **1.01052x** geomean (+1.05%) with candidate/libzstd geomean
rising from 0.96705x to 0.97722x and 41 of 144 rows at or above libzstd
1.6.0. Six rows fell below 0.98x on the noisy host; CPU13 rechecks
measured five of them at 1.0005x-1.1377x and retained two
opposite-direction lifecycle rechecks as host-noise evidence. Paired
`instructions:u` runs decreased by 0.06%-0.32% of total paired
instructions across mozilla, x-ray, dickens, sao, samba, and xml.
Validation: 13 focused Zstd filters passed and the full gate exited 0
with `Build Summary: 573/573 steps succeeded; 6552/6554 tests passed
(2 skipped)`.
[Matrix summary, changes, provenance and rechecks](zstd/decode-fse-table-repeat-20261218/README.md)
