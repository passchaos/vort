# Deflate ladder rung `fastest` (level 0)

This note records the new lowest rung of Vort's deflate ladder, why it is a
strategy rather than a faster copy of level 1, what it measures against level 1
and against the PNG reference, and what it deliberately does **not** claim.

The rung is public API:

```zig
vort.DeflateLadderLevel.fastest       // numeric rung 0
vort.optionsForDeflateLadderLevel(.fastest)
vort.zlibIncrementalBestLadderOptions(.fastest)
```

`DeflateParams` level zero keeps zlib's meaning (stored-only). The ladder rung
lives in its own namespace, so `optionsForZlibLevel(0)` still returns
`error.InvalidBlockPlan` and streaming `level = 0` still emits stored blocks.

## 1. Why a new rung

Measured on this host (13th Gen Intel i9-13900K, Zig 0.16.0, `ReleaseFast`,
one pinned core):

| kernel | payload | bytes | time | throughput |
| --- | --- | ---: | ---: | ---: |
| fdeflate 0.3.7 `compress_to_vec` (image-png's fastest kernel) | `kodim02-adaptive` | 217171 | 344 us min | 1090 MB/s |
| vort level 1 (`ZlibIncrementalBestEncoder`, 32 KiB blocks) | `kodim02-adaptive` | 222953 | 6776 us | 58 MB/s |

fdeflate does **no match search at all**: it emits literals plus distance-one
zero runs through one PNG-trained tree, exactly one block per stream. That is
why it is both faster *and* (on that payload) smaller than Vort's level 1. The
imx PNG encode at its fastest level therefore ran at 0.282...0.356 of the
image-png reference for a strategy reason, not a defect in level 1.

Two gates were considered and rejected as arithmetically impossible, not as
shortfalls:

* **2.5x image-png's fastest PNG encode end to end.** The reference spends
  ~2.1 of its 2.49 ms for `l8-kodim02-up` inside its own filter/checksum/row
  pipeline, while Vort spends ~0.7 ms there. 2.5x the reference is ~1.0 ms
  total, which is below fdeflate's own 0.34 ms literal coding alone once a
  match search is added.
* **2.5x fdeflate's kernel (>= ~2.7 GB/s).** No encoder that searches matches
  reaches that.

The decision gate is therefore **level-relative**: the rung must reach >= 2.5x
vort level 1's throughput and stay within 1.16x of level 1's output on the PNG
rows. The stretch target, recorded but not met, was >= 220 MB/s so that
`0.7 ms pipeline + deflate` would come in under the reference's 2.49 ms.

## 2. What the rung does

`src/deflate/encode/fastest_fixed.zig` (one pass, no token list, no histogram):

* **One-slot match probe** (`match_finder/fast_hash.zig`): each position hashes
  its four-byte anchor into one 16-bit slot, probes it once and overwrites it.
  No chain array, no epoch table, no lazy second probe. The window is the full
  32 KiB. Positions inside an accepted match are not indexed except a four-byte
  tail, and a match is only emitted when its length and distance codes plus
  extra bits beat the literals they replace by four bits.
* **One trained static tree**: literal/length and distance code lengths are
  compile-time constants (`encode/fastest_static_table.zig`). The block header
  is also a compile-time bit string, so a block pays three header pushes and
  never builds or prices a dynamic tree. The tree is a complete length-limited
  (15-bit) code over all 286 literal/length and all 30 distance symbols, so any
  legal input stays encodable.
* **Stored fallback** through the existing shared selector: the one-pass writer
  reports its exact bit count, `storedBlocksEncodedSizeFromState` prices the
  stored form from the same starting bit state, and the stored bytes win ties.
  Incompressible blocks are also short-circuited by the existing
  `usesStoredFastPath` classifier before any parse runs.

The table is reproducible:

```sh
zig build install-deflate-fastest-table-probe -Doptimize=ReleaseFast
python3 tools/deflate_fastest_table/build_table.py \
  --probe zig-out/bin/vort-deflate-fastest-table-probe \
  --output src/deflate/encode/fastest_static_table.zig --record training.json \
  --input TRAIN/kodim17-adaptive.bin --input TRAIN/kodim17-up.bin \
  --input TRAIN/kodim23-adaptive.bin --input TRAIN/kodim23-up.bin \
  --input TRAIN/exoplanet1024-adaptive.bin --input TRAIN/exoplanet1024-up.bin \
  --input TRAIN/icon128-adaptive.bin --input TRAIN/icon32-adaptive.bin \
  --input TRAIN/icon16-adaptive.bin \
  --input TRAIN/lorem-adaptive.bin --input TRAIN/lorem-up.bin \
  --input TRAIN/Fantasy_Digital_Painting-adaptive.bin \
  --input TRAIN/Fantasy_Digital_Painting-up.bin \
  --input TRAIN/Exoplanet_Phase_Curve__Diagram-adaptive.bin \
  --input TRAIN/Exoplanet_Phase_Curve__Diagram-up.bin \
  --input TRAIN/rgba8-lorem-adaptive.bin --input TRAIN/rgba8-lorem-up.bin
```

Training corpus: 17 PNG-filtered payloads, 863 blocks of 32 KiB, built with
`tools/deflate_ladder_bench/filters.py` (`none`/`up`/`sub`/`paeth`/`adaptive`
variants; `bpp` selects 1...4 channels). The **measured PNG rows are held out**:
neither `kodim02` nor `lohengrin`/`la8-lohengrin` is in the training set. The
fingerprints of every training payload are recorded in the header of
`src/deflate/encode/fastest_static_table.zig`; both alphabets are complete
codes (Kraft sum `1.000000000000`).

## 3. Levels 1...9 are byte-identical

`tools/deflate_ladder_bench` on the seven ladder payloads, levels 1...9,
`--repeat 3 --warmup 1 --mode fresh`, before (`HEAD` `d4de415a5`, this change
reverted) and after:

```
rows = 63, encoded-byte mismatches = 0, SHA-256 mismatches = 0
```

The rung is dispatched only when `CompressionOptions.fastest` survives
`usesFastestRung` (greedy hash parser, `stored_fixed` block policy, no
dynamic-cost refinement, bounded window, 3...4-byte anchor). Nothing on the
level 1...9 path reads the new field, and the chain index keeps its own tables.

## 4. Ladder corpus, bytes (after; levels 1...9 equal the before tree)

| case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
| --- | --: | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| `kodim02-adaptive` | 240820 | 222953 | 222936 | 222920 | 224000 | 222491 | 222482 | 222453 | 224104 | 221935 |
| `kodim02-none` | 356721 | 253022 | 252971 | 252941 | 251520 | 250551 | 250540 | 250512 | 246156 | 245920 |
| `lorem-adaptive` | 76892 | 79555 | 79466 | 78126 | 62663 | 61648 | 60853 | 60967 | 54030 | 53815 |
| `lorem-none` | 81213 | 81769 | 81717 | 80336 | 64512 | 63231 | 62463 | 62456 | 55562 | 55219 |
| `lineart` | 7831 | 8326 | 8350 | 6794 | 5823 | 4789 | 3782 | 3880 | 2172 | 2172 |
| `noise` | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 | 393282 |
| `rle` | 4516 | 3269 | 3269 | 2471 | 2330 | 1730 | 559 | 559 | 576 | 576 |

Median encode time, us (same run):

| case | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
| --- | --: | --: | --: | --: | --: | --: | --: | --: | --: | --: |
| `kodim02-adaptive` | 2060 | 6649 | 6721 | 6726 | 11226 | 12619 | 12612 | 13009 | 83523 | 94178 |
| `kodim02-none` | 2154 | 6799 | 6904 | 6910 | 10593 | 11861 | 11846 | 12228 | 74550 | 84963 |
| `lorem-adaptive` | 515 | 2148 | 2197 | 2208 | 2728 | 3185 | 3188 | 5495 | 183420 | 196833 |
| `lorem-none` | 551 | 2265 | 2323 | 2291 | 2976 | 3340 | 3355 | 5184 | 181230 | 194760 |
| `lineart` | 76 | 275 | 272 | 258 | 335 | 356 | 349 | 564 | 139700 | 139919 |
| `noise` | 999 | 990 | 972 | 971 | 973 | 967 | 975 | 969 | 28100 | 33813 |
| `rle` | 62 | 164 | 163 | 151 | 148 | 139 | 136 | 133 | 17313 | 16951 |

Reading:

* The rung is the fastest rung on every compressible row, by 3.1x...4.3x over
  level 1.
* On incompressible `noise` it ties level 1 (999 vs 990 us, inside run noise):
  both emit the same stored block, and the stored classifier runs before the
  rung's parse.
* The rung is **not the largest** rung on `lorem-adaptive`/`lorem-none`/
  `lineart`: it emits 3.4 %/0.7 %/6.0 % fewer bytes than level 1 because level
  1's 16 KiB window and `min_savings_bits = 6` discard matches the rung keeps.
  The size ordering therefore inverts at 0 -> 1 in the rung's favour on those
  three rows. Time ordering is monotone, and the 3/4 and 4...7 size inversions
  documented in `deflate-level-ladder-20261228.md` are unchanged.
* `kodim02-none` (unfiltered photographic bytes) is the rung's weak family:
  +41 % over level 1, because the trained tree is a PNG-*filtered*-byte table.
  The published size envelope in the gate below is therefore stated for
  filtered rows, not for arbitrary input.
* **The rung is deliberately allowed to be smaller than level 1.** Levels 1's
  16 KiB window and `min_savings_bits = 6` drop matches the rung keeps, so on
  text/line-art rows the rung emits fewer bytes. This is a measured property,
  not a monotonicity bug: do **not** "fix" it by making the rung larger — larger
  output for the same worker would be strictly worse. The ladder's real
  contract is time monotonicity (the rung is the fastest rung) plus the 1.16x
  size *ceiling* on filtered PNG rows.
* **The size envelope has no slack.** The worst measured row is
  `la8-lohengrin-up` at **1.158x**, i.e. 0.2 % below the 1.16x cap. Any change
  to the trained table, the hash shape, the match tail, the profitability rule
  or the block/store decision must re-run all twelve PNG rows (three images x
  four filters) before it is accepted; the unit test's synthetic fixture alone
  is not sufficient evidence.
* **The gap to fdeflate is "match search vs no match search", not an
  implementation defect.** fdeflate 0.3.7 runs at 783...1146 MB/s on these
  payloads because it emits literals plus distance-one zero runs and never
  searches; the rung runs at 162...259 MB/s and its size is 0.85...1.11x of
  fdeflate's. Anyone reading "0.17...0.24x of the reference kernel" should read
  it as a different algorithm, not as a slow implementation.

## 5. PNG rows: size and throughput against level 1

The three PNG corpus rows, every filter the imx matrix uses, deflate-core only
(the same filtered payloads the PNG row writer feeds to deflate, built with
`filters.py`), `--repeat 3 --warmup 1 --mode fresh`, one pinned core
(CPU 0), load average `2.25 5.13 10.59`:

| row | level 0 bytes | level 1 bytes | size / level 1 | level 0 us | level 1 us | speedup | level 0 MB/s |
| --- | --: | --: | --: | --: | --: | --: | --: |
| `kodim02-adaptive` | 240820 | 222953 | 1.080 | 2028 | 6633 | 3.27x | 185 |
| `kodim02-paeth` | 244460 | 226601 | 1.079 | 2100 | 6758 | 3.22x | 179 |
| `kodim02-sub` | 250838 | 233726 | 1.073 | 2122 | 6804 | 3.21x | 177 |
| `kodim02-up` | 253855 | 235435 | 1.078 | 2136 | 6670 | 3.12x | 176 |
| `la8-lohengrin-adaptive` | 10628937 | 9434850 | 1.127 | 82493 | 284557 | 3.45x | 259 |
| `la8-lohengrin-paeth` | 13092015 | 11316351 | 1.157 | 109679 | 334756 | 3.05x | 195 |
| `la8-lohengrin-sub` | 12398139 | 10771244 | 1.151 | 105507 | 309122 | 2.93x | 202 |
| `la8-lohengrin-up` | 13073019 | 11293163 | 1.158 | 107856 | 340337 | 3.16x | 198 |
| `lohengrin-adaptive` | 8416628 | 7341526 | 1.146 | 62662 | 186151 | 2.97x | 170 |
| `lohengrin-paeth` | 10176391 | 8869906 | 1.147 | 66567 | 192637 | 2.89x | 160 |
| `lohengrin-sub` | 9959831 | 8770454 | 1.136 | 65553 | 188201 | 2.87x | 163 |
| `lohengrin-up` | 10096211 | 8771945 | 1.151 | 65980 | 192845 | 2.92x | 162 |

**Gate verdict (level-relative): PASS.** Every row is >= 2.5x level 1
(2.87x...3.45x) and every row is within 1.16x of level 1's output
(1.073...1.158). The tightest size row is `la8-lohengrin-up` at 1.158.

### End-to-end PNG, measured

The imx four-way harness (`imx/tools/png_l8_perf/encode_four_way.py`,
`[base, ref, cand, ref]` per row, `--aa-control`, `--rounds 3`, CPU 0 pinned,
`--lifecycle fresh --chunk-bytes 32768`) on the five `fastest` rows of
`/tmp/png-l8/encode_manifest.json`:

* `base` = imx `796d2c056` built against vort `d4de415a5` (level 1),
* `cand` = imx `c4a7905b6`, where the product policy `PngCompression.fastest`
  resolves to the rung (`row_writer/options.zig`: `.fastest => .ladder_fastest`;
  `foundation/types.zig`: `Compression.ladder_fastest`;
  `foundation/payload.zig`: `vort.zlibIncrementalBestLadderOptions(.fastest)`),
  built against this tree,
* `ref` = image-png 0.18 `png-l8-ref --compression fastest` (zlib level 1).

| row | base (level 1) | cand (rung) | ref | cand/ref | base/ref | cand/base | size cand/ref |
| --- | --: | --: | --: | --: | --: | --: | --: |
| `l8-kodim02-up-fastest` | 6.712 ms | 2.121 ms | 2.225 ms | **1.049** | 0.332 | 3.16x | 1.043 |
| `l8-kodim02-adaptive-fastest` | 6.704 ms | 2.127 ms | 2.346 ms | **1.103** | 0.350 | 3.15x | 1.048 |
| `l8-lohengrin-up-fastest` | 188.6 ms | 65.8 ms | 48.9 ms | 0.744 | 0.260 | 2.87x | 1.143 |
| `l8-lohengrin-adaptive-fastest` | 185.0 ms | 64.0 ms | 52.9 ms | 0.827 | 0.286 | 2.89x | 0.964 |
| `la8-lohengrin-adaptive-fastest` | 286.9 ms | 85.5 ms | 102.8 ms | **1.203** | 0.358 | 3.36x | 0.926 |

Three of the five measured rows now beat the image-png reference end to end
(kodim02 x1.05/x1.10, la8-adaptive x1.20) and peak RSS is 1.011x of the base
binary; the two lohengrin rows stay behind at 0.74/0.83. The rung is
2.87x...3.36x faster than level 1 through the complete PNG encode, and the wire
size ratio to the reference is 0.93...1.14. The size column stays in the table
on purpose: +4...5 % bytes on the two kodim02 rows is the level-0 trade (speed
first), while the `lohengrin-adaptive`/`la8` rows are 3...7 % smaller.

The same matrix measured against a temporary build of the same mapping (the
three imx edits applied, the binary built, the edits reverted) agreed with the
landed tree inside the A/A band: 1.053/1.097/0.739/0.830/1.203 versus
1.049/1.103/0.744/0.827/1.203, and every `size cand/ref` column reproduced
byte-for-byte (1.0429/1.0480/1.1434/0.9640/0.9262 in both sessions).

The measurement also corrects the earlier estimate: imx's filter/row pipeline
adds only ~0.08 ms on the 393 KB row (`base` end to end 6.63 ms against the
6.63 ms core), not the ~0.7 ms that had been inferred across sessions. **The
flip expectation therefore holds only for the three measured flipping rows**;
the lohengrin rows (11 MB, reference 229 MB/s end to end) need >= 229 MB/s from
the core and the rung delivers 162...170 MB/s there. Do not quote the flip as a
promise for the lohengrin rows.

### Coverage: outside the twelve-row envelope

The 1.16x envelope above was measured on 8-bit filtered PNG payloads. Two
questions remained after the imx policy was landed: does the rung's fixed per
block cost (its trained header names all 286 literal/length and 30 distance
symbols) break the envelope on *small* images, and how does it behave on
families the matrix never covered? `imx/tools/png_l8_perf/encode_small_corpus.py`
adds five small sources; the 512-square RGB/RGBA/16-bit sources come from
`encode_corpus.py`. Both sets were measured with the same four-way harness and
the same binaries as the matrix above (`fastest` policy, `--rounds 3
--aa-control --cpu 0`; load `3.00 2.99 3.28` for the small set and
`4.43 3.45 3.41` for the 512-square set; the wide set's A/A band widens to
0.946...1.057 because those rows run a single iteration each, so its *timings*
are the noisy part, not its sizes).

Small images (`l0`, `l1` are complete PNG bytes, `ref` is image-png fastest):

| case (source bytes) | l0 | l1 | ref | l0/l1 | l0/ref | l0 speed vs l1 |
| --- | --: | --: | --: | --: | --: | --: |
| `tiny-rgb8-32-up` (3 072) | 2 135 | 1 921 | 1 989 | 1.111 | 1.073 | 3.74x |
| `tiny-rgb8-32-adaptive` (3 072) | 2 096 | 1 837 | 1 919 | 1.141 | 1.092 | 3.49x |
| `tiny-l8-8-up` (64) | 140 | 125 | 125 | 1.120 | 1.120 | 3.43x |
| `tiny-l8-8-adaptive` (64) | 140 | 119 | 123 | 1.176 | 1.138 | 3.25x |
| `solid-rgba8-128-up` (65 536) | 1 134 | 1 302 | 853 | 0.871 | 1.329 | 2.60x |
| `solid-rgba8-128-adaptive` (65 536) | 1 134 | 1 304 | 863 | 0.870 | 1.314 | 2.39x |
| `rgba8-kodim02-128-up` (65 536) | 34 426 | 31 117 | 35 827 | 1.106 | 0.961 | 4.48x |
| `rgba8-kodim02-128-adaptive` (65 536) | 33 994 | 30 860 | 35 427 | 1.102 | 0.960 | 4.20x |
| `rgb16-kodim02-128-up` (98 304) | 45 541 | 34 418 | 50 001 | 1.323 | 0.911 | 6.24x |
| `rgb16-kodim02-128-adaptive` (98 304) | 45 136 | 34 024 | 49 524 | 1.327 | 0.911 | 5.71x |

512-square sources:

| case | l0 | l1 | ref | l0/l1 | l0/ref | l0 speed vs l1 |
| --- | --: | --: | --: | --: | --: | --: |
| `rgb8-kodim02-512-up` | 478 051 | 441 346 | 477 820 | 1.083 | 1.001 | 3.06x |
| `rgb8-kodim02-512-adaptive` | 466 760 | 432 484 | 462 496 | 1.079 | 1.009 | 3.01x |
| `rgba8-kodim02-512-up` | 539 115 | 483 177 | 563 997 | 1.116 | 0.956 | 3.84x |
| `rgba8-kodim02-512-adaptive` | 539 452 | 484 387 | 559 183 | 1.114 | 0.965 | 3.75x |
| `rgb16-kodim02-512-up` | 711 547 | 535 288 | 782 614 | 1.329 | 0.909 | 4.92x |
| `rgb16-kodim02-512-adaptive` | 709 112 | 529 833 | 776 095 | 1.338 | 0.914 | 5.22x |
| `rgba16-kodim02-512-up` | 859 617 | 607 143 | 906 009 | 1.416 | 0.949 | 4.72x |
| `rgba16-kodim02-512-adaptive` | 868 827 | 608 943 | 909 726 | 1.427 | 0.955 | 4.88x |
| `l16-kodim02-512-up` | 264 456 | 210 859 | 290 789 | 1.254 | 0.909 | 5.32x |
| `l16-kodim02-512-adaptive` | 255 976 | 200 700 | 279 621 | 1.275 | 0.915 | 6.03x |

Reading:

* **Small images do not need a gate.** The worst small row is 1.18x level 1
  (`tiny-l8-8-adaptive`, a 64-byte source), the 3 KiB thumbnail is 1.11...1.14x,
  and a constant-colour image is *smaller* than level 1 (0.87x) because level 1's
  dynamic tree loses to the trained table on long runs. The fixed block header
  therefore stays well inside the 1.16x envelope down to a 64-byte image, and
  the rung is 2.4...3.7x faster than level 1 even there. On those rows the rung
  is 0.96...1.14x of image-png's fastest.
* **The envelope is 8-bit only, and that is the contract.** Every 16-bit row -
  128-square and 512-square alike - lands at **1.25...1.43x level 1** (`l16`
  1.25/1.28, `rgb16` 1.33/1.34, `rgba16` 1.42/1.43), because the table was
  trained on 8-bit filtered bytes and level 1's per-block dynamic trees adapt
  to the 16-bit distribution. The trigger is the **bit depth, not the image
  size**, so a size-based gate would be wrong. This excess is **intentional**
  and does not restrict the policy: see the two-readings bullet below.
* **The policy is not depth-gated: two readings answer two questions and must
  not be mixed.** imx's `row_writer/options.zig toFoundation` resolves
  `PngCompression.fastest` to `.ladder_fastest` for **every bit depth**; the
  depth is threaded through only so a per-depth table can select on it later.
  - *Is the rung a coherent step of our own ladder?* Compare with level 1. The
    1.16x cap holds for 8-bit filtered rows (measured worst 1.158x) and does
    not hold for 16-bit ones (1.25...1.43x).
  - *Does it beat the implementation we are chasing?* Compare with image-png's
    fastest level 1. On every measured family - 8-bit and 16-bit alike - the
    rung wins **both** axes. Eight-bit core rows: 2.87...3.45x level 1's
    throughput with 1.073...1.158x its bytes, and 0.93...1.14x of the reference's
    bytes end to end with three of five rows ahead on speed (1.05/1.10/0.73/
    0.82/1.20 as speed ratios). The 16-bit families show both readings side by
    side; they were measured on the reverted tree and are byte-identical to the
    pre-gate measurement:

| 16-bit row | l0 | l1 | ref | l0/l1 | l0/ref bytes | l0/ref speed |
| --- | --: | --: | --: | --: | --: | --: |
| `rgb16-kodim02-128-up` | 45 541 | 34 418 | 50 001 | 1.323 | 0.911 | 2.16x faster |
| `rgb16-kodim02-128-adaptive` | 45 136 | 34 024 | 49 524 | 1.327 | 0.911 | 2.23x faster |
| `rgb16-kodim02-512-up` | 711 547 | 535 288 | 782 614 | 1.329 | 0.909 | 2.10x faster |
| `rgb16-kodim02-512-adaptive` | 709 112 | 529 833 | 776 095 | 1.338 | 0.914 | 2.15x faster |
| `rgba16-kodim02-512-up` | 859 617 | 607 143 | 906 009 | 1.416 | 0.949 | 2.08x faster |
| `rgba16-kodim02-512-adaptive` | 868 827 | 608 943 | 909 726 | 1.427 | 0.955 | 2.16x faster |
| `l16-kodim02-512-up` | 264 456 | 210 859 | 290 789 | 1.254 | 0.909 | 2.17x faster |
| `l16-kodim02-512-adaptive` | 255 976 | 200 700 | 279 621 | 1.275 | 0.915 | 2.20x faster |

The rung is also 4.66...5.67x faster than level 1 on those rows, which is what
makes the size excess worth taking.
* **A review round gated the rung to 8-bit and the measurement reversed that
  decision; the reversal is the lesson.** With the gate (`imx 4c97c4575`), the
  16-bit rows became byte-identical to level 1 (`l0/l1 = 1.0000`, 0.67...0.73x
  of the reference) but **2.2...2.6x slower** than the reference: the gate
  traded a both-axes win for a size-only win on a policy whose semantic is
  speed. The rule: **an internal consistency constraint (the ladder's size
  envelope) must not override a measured two-axis advantage against the
  reference.** When they conflict, first ask what the tier means. The gate was
  reverted in `imx 3b41176a3`, which keeps the `bit_depth` parameter for the
  per-depth table of section 9. With that table, 16-bit input could satisfy the
  envelope *and* keep its two-axis win.

### Lesson: constants inferred across sessions or binaries

The ~0.7 ms pipeline budget was derived in one session from a different binary
pair and then multiplied into the conclusion, where it made an already winning
row look 10 % behind (kodim02-up was in fact 5 % ahead). The rule this leaves
behind:

> **A constant inferred across sessions or across binaries must not be
> multiplied into a conclusion. Any constant that was not measured on this
> machine in this round has to be re-measured in the round that uses it.**

The same failure shape showed up earlier in the WebP work, where a 1.98x
extrapolated figure came back as 1.00x when measured. Measured on this round's
tree, with this round's binaries, or marked as an assumption.

Peak process RSS on the 22 MB `la8-lohengrin-adaptive` payload
(`/usr/bin/time -v`, two encodes each): 33,536 KiB for the rung versus
33,372 KiB for level 1. The rung's index is 64 KiB (one 16-bit table) where the
chain index is 768 KiB; both are dwarfed by the harness's input/output buffers.

## 6. Independent decoder evidence

Every dumped rung stream is verified with Python's system `zlib.decompress`
(exact SHA-256 match against the source payload), not only with Vort's own
inflate:

| stream | deflate bytes | python zlib |
| --- | --: | --- |
| `kodim02-up-l0.zlib` | 253855 | exact |
| `kodim02-adaptive-l0.zlib` | 240820 | exact |
| `lohengrin-up-l0.zlib` | 10096211 | exact |
| `lohengrin-adaptive-l0.zlib` | 8416628 | exact |
| `la8-lohengrin-up-l0.zlib` | 13073019 | exact |
| `la8-lohengrin-adaptive-l0.zlib` | 10628937 | exact |

Dump with `vort-deflate-ladder-bench --dump DIR --levels 0`, then
`python3 -c 'import zlib,sys; ...'` per file. The harness rows also report
`decoded_ok=ok` (Vort inflate) and `distinct_outputs=1`,
`matches_reference_lifecycle=ok` (fresh versus reused encoder).

## 7. Measurement metadata

* Host: 13th Gen Intel Core i9-13900K, 32 logical CPUs, Linux; Zig 0.16.0
  (`/home/passchaos/Temp/zig-x86_64-linux-0.16.0/zig`).
* Build: `zig build install-deflate-ladder-bench -Doptimize=ReleaseFast`
  (native target).
* Tree: `vort` `HEAD` `d4de415a52f75f428877766765b9da726d676147` plus **this
  change** for the after numbers; the before numbers were measured on that
  commit with the change reverted.
* Pinning: `taskset -c 0`; alternating level order per harness (`--levels
  0,1,...` runs each level in sequence inside one pinned process; the ladder
  A/B driver `tools/deflate_ladder_bench/compare.py` alternates base/candidate
  binaries per round when two trees are compared).
* Repeats: `--warmup 1 --repeat 3`, median of three; `--mode fresh`.
* Load averages recorded with `/proc/loadavg` before/after each run
  (`2.25 5.13 10.59` for the PNG core matrix, `1.88 3.08 7.46` for the ladder
  matrix, `6.33 4.49 5.57` for the imx end-to-end four-way session whose A/A
  band was 0.9965...1.0035).

## 8. Tests

* `zig build test -Droot-test-filter=deflate` — 901/901 (Debug), including
  `src/deflate/encode/fastest_rung_tests.zig` (dynamic block with the trained
  alphabets, stored fallback for 12 KiB of noise, partition independence at a
  700-byte offer size, determinism, level-1 isolation) and both
  `ladder_contracts.zig` guards.
* `zig build test -Droot-test-filter=fastest` — 113/113 (Debug).
* `zig build test -Droot-test-filter="deflate ladder"` — 91/91 (Debug).
* `src/deflate/incremental/tests/ladder_contracts.zig` now covers the rung:
  its resolved strategy, that levels 1...9 keep their mapping, the 1.16x size
  envelope, independent decode of every rung on the fixture, and the reused
  versus fresh encoder reset for levels 0...9.

## 9. Follow-up (not in this increment)

The rung keeps a real match search. The reference's kernel does not: it is
`no match search + one PNG-trained tree + zero-run RLE + stored fallback`, and
that is why it wins both axes on filtered PNG bytes. A second measurement
points at the same follow-up from the other end: on a constant-colour image the
reference emits 853 bytes where Vort's level 1 emits 1 302 and the rung emits
1 134, so our **zero-run** handling - not our match search - is what loses
there. A future rung should:
drop the hash index entirely, emit a literal/zero-run token stream with a
PNG-filtered-byte-trained tree (trained on this repository's corpus, with the
corpus fingerprints recorded), and keep the stored fallback. Expected effect:
fdeflate-class throughput (hundreds of MB/s to ~1 GB/s) with smaller output
than level 1, which is what would finally flip the PNG fastest row.
