# Brotli Base64 literal modeling

`BrotliPlannedEncodeOptions.base64` and
`BrotliPlannedStreamChunksOptions.base64` accept a
`BrotliBase64LiteralOptions` value. The option is available with planned
one-shot, reusable, incremental, and callback encoding.

```zig
const wire = try vort.brEncodePlannedStreamWithOptionsAlloc(allocator, input, .{
    .quality = 5,
    .base64 = .{ .min_region_len = 2048, .max_regions = 16 },
});
defer allocator.free(wire);
```

Within each meta-block the encoder looks for the exact `;base64,` marker
followed by contiguous characters from `A–Z`, `a–z`, `0–9`, `+` and
`/`. A delimiter or `=` ends the region. `min_region_len` ranges from
1 to 16 MiB and defaults to 2,048. `max_regions` caps the qualifying
input regions per meta-block and defaults to 16. Zero disables the
proposal. The default detection scope is one meta-block.

## Tracking across meta-blocks

Set `.base64 = .{ .cross_meta_blocks = true }` to recognize a marker split
across meta-blocks and continue classifying a payload in later blocks.
The encoder counts the length of the contiguous payload through the current
block. Once that total reaches `min_region_len`, the part in the current
block can use the Base64 model. A qualifying continuation counts as one
region in that block. Earlier fragments have already been encoded.

The encoder updates its lexical state after publishing a block. It carries
that state through flush and metadata operations and starts fresh for a new
stream or an independently encoded continuation. The state records a marker
prefix or a saturated payload length. The chunked and incremental options
let callers set meta-block boundaries with quality presets.
[Public HTML and CSS validation](../performance/br/base64-cross-meta-block-20261212.md)

The encoder maps each marked region through the command plan's literal
inserts. It can use one literal tree for those symbols and one for the
other symbols in the same block. LZ77 and dictionary copies continue to
participate in the command plan. The new representation competes on
encoded size, including the cost of the block switches and second tree.
A Base64 proposal must beat the incumbent to replace it. The existing encoder
budgets cover proposal storage and entropy work. The output uses the
ordinary Brotli literal block syntax.

libbrotli also detects marked Base64 regions and has a separate search
policy for them. The interoperability probe enables that policy in the
reference encoder and decodes streams in both directions.
[libbrotli Base64 search](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/enc/backward_references_inc.h#L38)

The 7,513-byte mixed fixture at quality 5 and window 16 contains two
marked regions. The reference build is libbrotli 1.2.0 from commit
`558fc647cdaf391228d614ca85f711e02e4e583b`.

| Encoder | Disabled bytes | Enabled bytes |
| --- | ---: | ---: |
| Vort one-shot | 5,650 | 5,018 |
| Vort chunked and incremental | 5,090 | 5,019 |
| libbrotli | 5,306 | 5,189 |

The control fixture without qualifying regions, a zero region cap, and
the length threshold above the fixture all reproduce each encoder's
disabled wire byte for byte.

```sh
zig build -j2 test-br-base64 test-br-base64-wasm
zig build -j2 -Doptimize=ReleaseFast run-br-base64-diff -- \
  --libbrotli-encoder /path/to/libbrotlienc.so \
  --libbrotli-decoder /path/to/libbrotlidec.so \
  --libbrotli-common /path/to/libbrotlicommon.so
```
