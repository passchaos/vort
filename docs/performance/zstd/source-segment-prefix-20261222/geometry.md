# Geometry reconstructed from the six frozen sequence traces

The same recorded sequence belongs to each applicable failure column. The paired fraction counts each sequence once. A match requiring previous-block history is legal but cannot use the paired current-block copy. The history-output controls show counterfactual geometry and never take the production selection. The first two windows of each Huffman block cover sequence numbers 1–64 and 65–128. The last window includes sequences numbered 129 or higher whose starting literal cursor still lies in the first Huffman stream. A run crossing out of the first stream is charged to the stream in which it starts. The frozen literal headers provide the segment ends and frame ceiling.

| Row | Window | Paired / sequences | Distance <16 | Needs prior history | ML >16 | LL >16 | Segment remaining ≤16 | Output room <32 |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| dickens64 | 1–64 | 43 / 64 | 2 | 0 | 6 | 15 | 0 | 0 |
| dickens64 | 65–128 | 54 / 64 | 0 | 0 | 1 | 9 | 0 | 0 |
| dickens64 | First stream, 129+ | 328 / 385 | 2 | 0 | 22 | 33 | 1 | 0 |
| sao64 | 1–64 | 19 / 64 | 2 | 0 | 0 | 43 | 0 | 0 |
| sao64 | 65–128 | 29 / 64 | 0 | 0 | 0 | 35 | 0 | 0 |
| sao64 | First stream, 129+ | 282 / 502 | 0 | 0 | 0 | 220 | 0 | 0 |
| sao1m | 1–64 | 60 / 2368 | 2 | 2254 | 0 | 605 | 0 | 0 |
| sao1m | 65–128 | 149 / 2368 | 0 | 2150 | 0 | 602 | 5 | 0 |
| sao1m | First stream, 129+ | 2324 / 10742 | 1 | 7459 | 0 | 2764 | 55 | 0 |
| moz1m | 1–64 | 177 / 448 | 37 | 125 | 166 | 4 | 0 | 0 |
| moz1m | 65–128 | 196 / 448 | 14 | 95 | 183 | 2 | 0 | 0 |
| moz1m | First stream, 129+ | 904 / 3680 | 123 | 605 | 2140 | 2 | 884 | 0 |
| dickens64-history | 1–64 | 43 / 64 | 2 | 0 | 6 | 15 | 0 | 0 |
| dickens64-history | 65–128 | 54 / 64 | 0 | 0 | 1 | 9 | 0 | 0 |
| dickens64-history | First stream, 129+ | 328 / 385 | 2 | 0 | 22 | 33 | 1 | 0 |
| moz64-history | 1–64 | 33 / 64 | 26 | 0 | 13 | 2 | 0 | 0 |
| moz64-history | 65–128 | 45 / 64 | 14 | 0 | 7 | 0 | 0 | 0 |
| moz64-history | First stream, 129+ | 556 / 773 | 69 | 0 | 127 | 24 | 8 | 0 |

geometry.json includes the exact failure combinations, sole causes, the complete block, the first stream alone, its suffix starting at sequence 65, and all per-block raw counts. Raw/RLE literal blocks have no Huffman segment and are excluded from these percentages.
