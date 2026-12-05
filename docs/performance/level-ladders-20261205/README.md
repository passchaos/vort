# Deflate and Brotli level ladders, 2026-12-05

The [Zstd level ladder observation](../reusable-encoder-allocations-20261204/README.md#zstd-level-ladder-observation)
led to the same sweep for the other two codecs. Every Deflate level and
every Brotli quality was run on six 1 MiB Silesia prefixes through the
public one-shot level APIs, `RawDeflateEncoder.encodeLevelAlloc` and
`PlannedStreamEncoder.encodeChunksScratchWithOptions`. The probes were
built in ReleaseFast for `skylake+pku+sgx` at `ffad89b2`; no Deflate or
Brotli source on these paths has changed since. Each row is one timed call
after three warm-up calls, and the machine shared its other cores with a
full gate, so the times are indicative only. No codec source changed for
this observation.

## Deflate levels 2 and 3 select dynamic blocks

The first defect below is repaired. `optionsForZlibLevel(2)` and
`optionsForLevel(.fast)`, which is level 3, now select
`.stored_fixed_dynamic` as level 1 does. The change is two option values; the
parsers are unchanged. Through `RawDeflateEncoder.encodeLevelAlloc` on the
frozen inputs, HEAD `c4856cd0` against the change (`deflate-l23-ab.json.gz`;
five alternating pairs per warm row, three per cold full file):

| Level | Input | Size new / old | Time new / old |
| --- | --- | ---: | ---: |
| 2 | 64 KiB, 12 rows | 0.8497 | 0.8464 |
| 2 | 1 MiB, 12 rows | 0.8586 | 0.7871 |
| 2 | Full file, 12 rows | 0.8589 | 0.7861 |
| 3 | 64 KiB, 12 rows | 0.8496 | 0.8667 |
| 3 | 1 MiB, 12 rows | 0.8584 | 0.7883 |
| 3 | Full file, 12 rows | 0.8588 | 0.7841 |

Levels 2 and 3 return **14.4% smaller** frames and take **19% less time** on
the geomean of the 36 rows. No row is larger or slower: the size ratios span
0.7866–0.9654 and the time ratios 0.6679–0.9540. The time falls because a
fixed-Huffman block spends more bits on the same literals.

After the change levels 2 and 3 are within 0.5% of level 1 on every input
(`deflate-level-sweep-new.txt.gz`). Their deeper searches find little more
than the level 1 search inside the 16 KiB window. The ladder keeps three
smaller defects:

- Level 5 is larger than level 4 on `mr`: 1.6% at 64 KiB, 1.1% at 1 MiB and
  0.8% on the full file.
- Levels 8 and 9 still return the same frame on every input.
- Level 3 is larger than level 2 on `reymont` 64 KiB by 0.03%, and level 7
  larger than level 6 on `osdb` 64 KiB by 0.04%.

A new contract, `Deflate levels 2 and 3 never exceed level 1 and level 4
never exceeds level 3`, holds on generated text, binary, repetitive and
incompressible inputs. It orders levels 2 and 3 against level 1 only, because
the two can differ by a byte on a small input, and it starts the level 4
relation at one KiB, because a frame of a few dozen bytes can differ by one
byte between the hash and the lazy parser.

The full gate on `50ab702f` (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe --summary all`, 10:23–13:07) passed: **426/426
steps, 6151/6153 tests, 2 skipped, exit 0**, one test more than the gate on
`5d3d33e8`. The log carries the two known `failed command` noise lines. The
preset contract test now expects `.stored_fixed_dynamic` for the fast preset
and for levels 2 and 3.

## Deflate

The sweep below was taken before the repair.

| Input | L1 | L2 | L3 | L4 | L5 | L6 | L7 | L8 | L9 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `dickens` | 423,762 | 533,566 | 533,550 | 398,584 | 393,959 | 390,422 | 388,775 | 372,683 | 372,683 |
| `mozilla` | 687,463 | 712,092 | 711,810 | 673,779 | 672,894 | 672,602 | 672,288 | 658,039 | 658,039 |
| `x-ray` | 759,231 | 929,851 | 929,851 | 714,792 | 709,195 | 709,195 | 706,694 | 678,641 | 678,641 |
| `samba` | 374,729 | 393,118 | 392,608 | 353,860 | 351,795 | 351,452 | 350,709 | 318,590 | 318,590 |
| `xml` | 189,011 | 224,677 | 222,070 | 165,344 | 158,121 | 155,748 | 152,416 | 140,888 | 140,888 |
| `mr` | 363,744 | 456,509 | 456,159 | 352,440 | 356,353 | 354,791 | 354,448 | 325,621 | 325,621 |

- **Levels 2 and 3 are larger than level 1 on all six inputs**, by 3.6%
  (`mozilla`) to 25.9% (`dickens`). `optionsForZlibLevel(2)` and
  `optionsForLevel(.fast)`, which is level 3, select `.stored_fixed` blocks,
  so these levels never build a dynamic Huffman block. Level 1 has selected
  `.stored_fixed_dynamic` since `137b9142` (Let fastest deflate choose
  dynamic blocks); before that the fast preset had dropped the dynamic
  candidate for speed (`9ed4903d`), and levels 2 and 3 kept that setting.
- **Levels 8 and 9 return the same frame on all six inputs.**
- Level 5 is larger than level 4 on `mr` (356,353 against 352,440, 1.1%).
- Levels 8 and 9 take 12.9x–101.8x the level 6 time for frames 2.1%–9.2%
  smaller than level 7.

## Brotli

| Input | q0 | q1 | q2 | q3 | q4 | q5 | q6 | q7 | q8 | q9 | q10 | q11 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `dickens` | 493,442 | 455,772 | 434,895 | 407,318 | 398,184 | 386,945 | 381,757 | 379,975 | 377,232 | 374,395 | 373,061 | 374,120 |
| `mozilla` | 683,976 | 676,489 | 658,057 | 654,441 | 653,205 | 652,778 | 653,860 | 653,897 | 652,568 | 652,621 | 652,236 | 653,733 |
| `x-ray` | 789,309 | 901,064 | 680,832 | 672,400 | 639,686 | 629,391 | 626,336 | 624,408 | 657,732 | 657,468 | 657,468 | 658,430 |
| `samba` | 394,803 | 372,290 | 336,324 | 323,224 | 319,467 | 316,644 | 317,874 | 317,518 | 315,064 | 315,084 | 312,244 | 316,049 |
| `xml` | 236,197 | 198,587 | 180,683 | 159,227 | 155,779 | 150,205 | 147,727 | 146,206 | 144,061 | 142,331 | 141,411 | 142,488 |
| `mr` | 362,966 | 400,903 | 342,891 | 333,378 | 312,196 | 305,675 | 307,011 | 302,066 | 321,931 | 320,986 | 320,384 | 321,710 |

- **q1 is larger than q0** on `x-ray` (901,064 against 789,309, 14.2%) and
  `mr` (400,903 against 362,966, 10.5%).
- **q8 to q11 are all larger than q7** on `x-ray` (657,732–658,430 against
  624,408, 5.3%–5.4%) and `mr` (320,384–321,931 against 302,066,
  6.1%–6.6%).
- **q11 is larger than q10 on all six inputs**, by 0.1%–1.2%.
- q6 is larger than q5 on `mozilla`, `samba` and `mr`, by up to 0.4%.
- q5 takes longer than q6 and q7 on five of the six inputs: 4.51x q6 on
  `mozilla` (3,187 ms against 706 ms), 4.23x on `samba`, 2.24x on `mr`.

## What this means

All three codecs have default level ladders that are not monotonic. Zstd
levels 4 to 22 return one frame, Deflate levels 2 and 3 are worse than
level 1, and Brotli's highest qualities are worse than q7 on two inputs and
q11 is worse than q10 everywhere. The reference encoders do not have these
inversions: a higher level is never larger than a lower one in zlib,
libzstd or libbrotli.

The Deflate repair is done above. The Brotli inversions need a cause for the
q8–q11 losses on `x-ray` and `mr` and for the q1 loss, and the Zstd ladder
needs the decision described in the observation package.

## Artifacts

`deflate-level-sweep.txt.gz` and `br-level-sweep.txt.gz` hold the raw rows
of the first sweep (input, level, nanoseconds, wire bytes);
`deflate-level-sweep-new.txt.gz` holds the sweep after the repair and
`deflate-l23-ab.json.gz` every sample of the comparison. The probes are in
`timing-probes.tar.gz` of the observation package.
