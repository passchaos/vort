# Next direction: prepare large Huffman lookup during canonical fill

This is a bounded read-only routing audit, not an accepted optimization or
throughput claim. Current main src/zstd.zig SHA256 is
24faaefd3924aeca44e4a470db404ba385fc4a72fcefb2ccfcedc10b11b7e311,
matching the diagnostic coverage production preimage.

The current canonical builder already supports simultaneous Narrow7 fill
(src/zstd.zig:14994). CachedHuffmanTree carries the tree and Narrow7 only
(:2210). decodeLargeFourStreamHuffmanImpl subsequently calls buildComplete
(:14009), which checks and fills Complete11 by traversing the same canonical
nodes again (src/zstd/literals/huffman_lookup.zig:147). First prototype:
prepare caller-owned Complete11 through canonical fill after the X1 route is
selected, validate complete coverage, and let the decoder borrow the result.
Retain the reference builder and exact error/alias/treeless behavior.

SAO full L3 coverage reports 306 X1 blocks, 4,464,797 literal bytes,
222,417 five batches and zero eight batches. The block audit observes one
Huffman materialization per original block and no duplicate source offset.
The redundancy is subsequent lookup preparation rather than repeated block
decode. Retained source records are in the raw archive next-audit directory.

Native-DSO self-period profile shares for cold/prepared are:
Complete11 construction 1.819%/1.937%, tree decode 2.984%/2.992%,
five body/refill 27.183%/27.235%, guards 0.739%/0.541%.
Weights decode and required canonical construction remain necessary.
Sampling shares are not causal gain estimates and do not establish a 20%
SAO repair. Known-all-FSE/grouped generic, threshold-512, parser-proven,
whole-five ASM/GPR and 13-bit X2 experiments already have rejection records.

Workspace caches have four Huffman and four FSE slots. Known content size
above 512 KiB bypasses the reusable-cache route
(src/zstd/sequence/decode_policy.zig:82). SAO is 7,251,944 bytes.
Read-only tree-description census finds 306 distinct descriptions totaling
15,816 bytes and zero first/second-pass hits in a four-slot FIFO.
Retaining all 306 Complete11 tables alone would require 1,253,376 bytes;
SequenceDecodeWorkspace has a <=64 KiB static bound (:15439).
The census proves zero Huffman-cache hits with the current description key.
Decoded Complete11 equivalence and FSE-cache effects remain unmeasured.
Lifting the entire bypass or caching all frame tables lacks acceptance evidence.
Use a bounded caller-owned table and explicit borrow lifetime in the pilot.

Missing evidence: full-144 tree/lookup census, actual preparation eligibility,
complete lookup semantics including malformed/truncated input, direct-weight
and treeless transitions, Source/alias/X2 declines, peak memory, matched E2E
A/B and the unchanged non-regression/acceptance gates.
