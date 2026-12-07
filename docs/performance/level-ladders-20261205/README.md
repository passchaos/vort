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

## Brotli qualities 8 to 11 never exceed quality 7

The first Brotli defect above is repaired. From q8 on the schedule enables
the adaptive literal split. In `considerPlannedMetaBlockCommands` the
enhanced candidate used that plan in place of the plain literal candidate,
which is the legacy split or no split when the input proposes none, and at
q10 and q11 the joint context plan built on it took its place as well. Only
that one form was encoded, so nothing compared it with the plain form. On
binary inputs the adaptive split loses. Turning it off at q8 returned
620,315 bytes on `x-ray`, against 624,408 at q7, and 297,262 on `mr`,
against 302,066; turning it on at q7 produced 659,435 and 324,946. The
other differences between the two schedules (entropy feedback, the search
budgets, the dictionary probes and the 64 KiB stream blocks) each moved the
size by less than 1% in either direction.

The enhanced candidate is now encoded in up to three forms, the plain
literal candidate, the adaptive literal split and the joint context plan.
The smallest is kept, and the font and distance-parameter candidates that
derive from it start from that form. HEAD `a3e04505` against the change
through `PlannedStreamEncoder.encodeChunksScratchWithOptions`
(`br-ladder-sizes.txt.gz`):

| Quality | Rows | Size new / old | Range |
| --- | ---: | ---: | ---: |
| 7 (control) | 24 | 1.0000 | |
| 8 | 24 | **0.9735** | 0.9234–0.9984 |
| 9 | 24 | **0.9778** | 0.9291–0.9988 |
| 10 | 6 | **0.9775** | 0.9296–0.9991 |
| 11 | 6 | **0.9802** | 0.9392–0.9998 |

The rows are the twelve inputs at 64 KiB and 1 MiB for q7 to q9 and six of
them at 1 MiB for q10 and q11. No row is larger. After the change q8 to q10
return a smaller stream than q7 on every row, and q11 exceeds q7 by 0.11%
on `x-ray` and 0.02% on `mr`.

| Input | q7 | q8 old → new | q9 old → new | q10 old → new | q11 old → new |
| --- | ---: | ---: | ---: | ---: | ---: |
| `dickens` | 379,975 | 377,232 → 375,864 | 374,395 → 373,719 | 373,061 → 372,707 | 374,120 → 374,046 |
| `mozilla` | 653,897 | 652,568 → 651,530 | 652,621 → 651,694 | 652,236 → 651,405 | 653,733 → 653,077 |
| `x-ray` | 624,408 | 657,732 → 620,315 | 657,468 → 622,363 | 657,468 → 622,363 | 658,430 → 625,115 |
| `samba` | 317,518 | 315,064 → 311,530 | 315,084 → 312,563 | 312,244 → 311,002 | 316,049 → 315,344 |
| `xml` | 146,206 | 144,061 → 142,880 | 142,331 → 141,755 | 141,411 → 141,027 | 142,488 → 142,260 |
| `mr` | 302,066 | 321,931 → 297,262 | 320,986 → 298,235 | 320,384 → 297,842 | 321,710 → 302,135 |

The repair costs encode time, because the additional forms each encode a
whole meta-block. Instructions of one encode on the six 1 MiB inputs
(`br-ladder-instr.txt`), new / old:

| Quality | Geomean | Range |
| --- | ---: | ---: |
| 8 | 1.0781 | 1.0251–1.1862 |
| 9 | 1.0659 | 1.0203–1.1795 |
| 10 | 1.0080 | 0.9991–1.0399 |
| 11 | 1.0075 | 0.9868–1.0461 |

The forms share one command stream, so their command and distance sections
are identical; sharing that preparation between them is the way to remove
most of the cost.

Two defects of the Brotli ladder remain:

- **q11 exceeds q10 by 0.26%–1.4%.** q10 plans on 64 KiB stream blocks with
  the entropy split and q11 on 32 KiB blocks, so the q10 wire that q11
  retains per block is q10's wire for a 32 KiB block. Planning q11 on 64 KiB
  blocks with the entropy split does make q11 match or beat q10, but it
  takes 1.04x–5.6x longer: 3.4x on `mozilla`, 5.6x on `samba` and 2.5x on
  `xml` for gains of 0.4%, 1.6% and 1.3%. Without the entropy split the 64
  KiB blocks gain nothing. The change was built and measured, then dropped.
- **q1 exceeds q0** by up to 14.2% (`x-ray` 1 MiB), 10.5% on `mr` and 8.5%
  on `ooffice` 64 KiB. The two qualities use different dedicated parsers.

Smaller inversions stay: q9 exceeds q8 by up to 1.4%, q6 exceeds q5 by up
to 3.5% and q7 exceeds q6 by up to 3.6%.

A new contract, `br qualities 8 to 11 never exceed quality 7`, holds on
generated text, binary and mixed inputs. The Brotli suite passes 1766 tests
with one skip; the two CRC dispatch linkage tests need the kernel objects
of the full gate.

The full gate on `22cd3959` (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe --summary all`, 18:10–21:00) passed: **426/426
steps, 6152/6154 tests, 2 skipped, exit 0**, one test more than the gate on
`50ab702f`. The log carries the two known `failed command` noise lines.

## Brotli quality 1 gains the general writer

The q1 defect above is reduced, not removed. q0 and q1 use the same fragment
parser, but q0 writes its blocks with the one-pass writer and q1 with the
two-pass writer. The one-pass writer refuses any block that contains a
four-byte copy, which the parser emits on binary input, so on binary blocks
q0 falls through to the general writer while q1 stops at the two-pass
writer. Swapping the two writers between q0 and q1 moves the loss with the
two-pass writer: q1 with the general writer returns 745,002 bytes on
`x-ray` against 901,064, and 355,206 on `mr` against 400,903. The two-pass
writer also loses on text, by 4.6% on `dickens`.

q1 now continues to the general writer candidates after the two-pass
candidate and keeps the smaller block. HEAD `09f70704` against the change
through `PlannedStreamEncoder.encodeChunksScratchWithOptions`
(`br-q1-sizes.txt.gz`):

| Quality | Rows | Size new / old | Range |
| --- | ---: | ---: | ---: |
| 0 (control) | 36 | 1.0000 | |
| 1 | 36 | **0.9250** | 0.8268–0.9925 |
| 2 (control) | 36 | 1.0000 | |

The rows are the twelve inputs at 64 KiB, 1 MiB and full size. Every q1 row
is smaller. q1 exceeded q0 on fourteen of the thirty-six rows before, by up
to 14.3% on the full `x-ray`; it now exceeds q0 on one, `mr` at 64 KiB, by
1.4%. The cause that
remains is the parser: q1 keeps a six-byte anchor on text-like blocks where
q0 keeps five. A five-byte anchor for q1 was measured and dropped; it gains
0.3% on `dickens` and loses 2.2% on `reymont`, 2.2% on `xml` and 10.8% on
`nci`.

| Input | q0 | q1 old → new | q2 |
| --- | ---: | ---: | ---: |
| `dickens` | 493,442 | 455,772 → 434,803 | 434,895 |
| `mozilla` | 683,976 | 676,489 → 671,417 | 658,057 |
| `x-ray` | 789,309 | 901,064 → 745,002 | 680,832 |
| `samba` | 394,803 | 372,290 → 360,446 | 336,324 |
| `xml` | 236,197 | 198,587 → 190,145 | 180,683 |
| `mr` | 362,966 | 400,903 → 355,206 | 342,891 |
| `reymont` | 409,662 | 367,275 → 346,768 | 333,561 |
| `webster` | 409,922 | 373,168 → 354,912 | 334,367 |
| `nci` | 169,572 | 126,298 → 116,746 | 125,208 |
| `ooffice` | 645,241 | 686,336 → 619,182 | 604,132 |
| `sao` | 827,697 | 841,842 → 806,547 | 792,125 |
| `osdb` | 602,233 | 500,867 → 447,562 | 400,882 |

The general writer roughly doubles the work of a q1 block: instructions
rise by a geomean of **1.9985x** (1.8821–2.2146) on the twelve 1 MiB inputs
(`br-q1-instr.txt`). q1 takes about 27 ms per MiB after the change, between
q0 at 15–38 ms and q2 at 40–150 ms.

The change leaves one inversion between q1 and q2: q1 now returns a smaller
stream than q2 on `dickens` (by 0.02%) and `nci` (by 6.8%) at 1 MiB, and q2
is smaller on the other ten 1 MiB inputs and on 8 of the 12 64 KiB inputs.
q2 and q3 also stop at dedicated writers. Adding the general writer to them
was measured and not adopted: q2 gains 0.1%–5.1% for 1.3x–1.6x the time,
and q3 gains up to 0.4% for 1.25x–1.9x.

The ladder contract now keeps q1 within one percent of q0 and q8 to q11
within q7. The frozen q1 rows of six wire tables were re-encoded for the
new candidate set; every other row keeps its capture.

The full gate on `dfc685d1` (`zig build -j12 test check check-wasm
-Doptimize=ReleaseSafe --summary all`, 22:15–01:11) passed: **426/426
steps, 6152/6154 tests, 2 skipped, exit 0**, the same counts as the gate on
`22cd3959`. The log carries the two known `failed command` noise lines.

## What this means

All three codecs have default level ladders that are not monotonic. Zstd
levels 4 to 22 return one frame, Deflate levels 2 and 3 are worse than
level 1, and Brotli's highest qualities are worse than q7 on two inputs and
q11 is worse than q10 everywhere. The reference encoders do not have these
inversions: a higher level is never larger than a lower one in zlib,
libzstd or libbrotli.

The Deflate repair and the two Brotli repairs are done above. Brotli q1
exceeds q0 on one row, q2 and q1 are not ordered against each other, q11
still exceeds q10, and the Zstd ladder needs the decision described in the
observation package.

## Artifacts

`deflate-level-sweep.txt.gz` and `br-level-sweep.txt.gz` hold the raw rows
of the first sweep (input, level, nanoseconds, wire bytes);
`deflate-level-sweep-new.txt.gz` holds the sweep after the repair and
`deflate-l23-ab.json.gz` every sample of the comparison.
`br-ladder-sizes.txt.gz` holds the Brotli sizes before and after the repair
and `br-ladder-instr.txt` the instruction counts. `br-q1-sizes.txt.gz` and
`br-q1-instr.txt` hold the same for the q1 change. The probes are in
`timing-probes.tar.gz` of the observation package.
