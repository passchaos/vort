# PNG windowed decoding across borrowed IDAT spans

`decodePngWindowedZlibImageFromChunksWithOptions` accepts borrowed zlib
spans, caller-owned filtered history, PNG image info, decode options, and
caller output. It returns the same row count, output length and consumed zlib
length as the contiguous window API. Stored and fixed blocks, dynamic
Huffman blocks, and permitted trailers can span input slices. The decoder
checks disjointness of both writers against the complete descriptor table
and every input slice before reconstruction.

The semantic inflater borrows the current span and resumes at a token
boundary when another input span is needed. It can bridge up to 256 bytes
at a payload split. A separate 576-byte bound covers a fragmented dynamic
header, including the maximum encoded code-length population. A partial
span and the complete wire share the same DEFLATE token logic. The
ordinary contiguous read path keeps the existing output-boundary behavior.

## Same-process API comparison

A ReleaseFast native LLVM worker on an i9-13900K P-core (CPU 6) alternates
the existing streaming IDAT API and the new windowed IDAT API, using strict
zlib validation and the original image-png fixture slices. Each arm
reuses an explicit output and scratch. Each timed batch checks the full
raster SHA-256, output extents and exact compressed input consumption.
PNG chunk inventory, preparation and hashing are outside the timed region.
There are 16 pairs per image after two warmups per arm.

| Fixture | IDATs / payload | Streaming / windowed paired median | Streaming scratch | Windowed scratch |
| --- | ---: | ---: | ---: | ---: |
| Kodak17 RGB8 | 2 / 601,948 B | 4.010× | 35,840 B | 131,072 B |
| Screenshot RGBA8 | 21 / 170,703 B | 2.782× | 40,248 B | 131,072 B |

Paired geomean 95% intervals are 3.652–4.131× and 2.765–2.802×,
respectively. The windowed worker reserves a larger bounded history
buffer and releases complete reconstructed rows while retaining DEFLATE
lookback. Both API arms operate on prepared spans. The imx public decoder
also covers PNG envelope parsing and its previous full compressed copy.
[Per-image summary](summary.json) · [Raw samples](samples.tar.gz)

## Existing consumer control

With imx held at its previous source, upgrading only Vort reproduces
every complete image in the fifteen-file PNG suite. The first CPU 6
pairing records 0.97584× on `paletted-zune.png`. A separate 24-pair
control at 48 decodes per child gives 1.00353× with equal median peak RSS.
The same-binary median for that work is 1.01498×. All fourteen other
first-pass rows meet the 2% latency limit and all fifteen meet the 5%
RSS limit. [Samples](old-consumer-samples.tar.gz) · [Verification](legacy-verified.txt)

## Correctness and replay

Host Debug and ReleaseSafe cover fragment boundaries, code-length tables,
compressed and stored block transitions, complete reconstruction, exact
footer consumption, truncated input, Adler policy, output limits, descriptor
and payload overlap. AArch64 and 32-bit x86 ReleaseSafe run the focused
contracts through QEMU. The broader ReleaseSafe semantic, windowed and resumable suite passes 77/77. [Semantic tests](semantic-tests.txt) · [Host tests](host-tests.txt) · [AArch64](aarch64-tests.txt) · [32-bit x86](i386-tests.txt)

Build the included Zig 0.16 worker with `bash build-vort-peer.sh /path/to/vort`
in a scratch directory containing `vail/archive_crypto/src` at revision
`d93847a7e091c835406ee10c0a86fd064f1475dd`. Use the two inputs in
`tests/benches` from image-png `4ab5484248dc04e6b65ef52fb58b506f88e734f4`.
The manifest records their input and output hashes. Run `python3 vort-peer.py
--help` for the corpus, pinned CPU, statistics executable and output
directory options. [Benchmark driver](vort-peer.py) · [Worker](vort-peer.zig)
