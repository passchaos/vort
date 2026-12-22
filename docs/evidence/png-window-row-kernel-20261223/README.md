# Compile-time reconstruction kernels for windowed PNG

The contiguous and borrowed-IDAT decoders accept a `PngWindowedRowKernel`
describing a filter byte, pixel stride, batch height, minimum row length
and reconstruction function. They call it only when every row in the
batch is complete, has the requested filter, and is available for release.
The filtered input includes its row headers. The previous row and destination
are separate disjoint slices. The decoder retains the original compressed
input consumption, history lifetime, Adler order and error behavior.
The descriptor is a compile-time argument. The default public entry points
supply a null descriptor.

## Strict window API comparison

Both arms use the same ELF, prepared IDAT spans, 131,072-byte history and
output address on CPU 14 of an i9-13900K. The policy includes Adler checking
and strict trailing-data validation. One arm uses the existing window API
and the other supplies imx's Zev four-row RGB8 Paeth routine. Hashing is
outside timing. Every arm verifies the complete output and exact compressed
byte consumption. Two warmups and 18 alternating pairs run per image.

| Image | Standard / row-kernel paired median | Geomean 95% interval |
| --- | ---: | ---: |
| kodim07.png | 1.25718× | 1.22893–1.31986× |
| kodim02.png | 1.05260× | 0.97844–1.12368× |
| kodim23.png | 1.03050× | 1.02116–1.04473× |
| lorem_ipsum_screenshot.png | 0.99667× | 0.98557–1.00241× |

The RGBA screenshot is the geometry fallback control. Updating Vort on the
unchanged imx consumer also passes the 2% latency and 5% process RSS limits
on all fifteen locked PNGs. The original computed pixels and scoped heap
peaks match. [Strict results](summary.json) · [Raw API and legacy samples](samples.tar.gz) · [Legacy statistics](legacy-verified.txt)

## Functional checks and replay

The row kernel contract tests check both public inputs, late errors and the
visible reconstructed prefix. They verify that only two sentinel runs invoke
the callback after the first row has been published and sufficient history
has become releasable. A row-length mismatch retains the default path.

Unpack `replay.tar.gz` in a scratch directory, place the pinned Zev sources
at `zev/src` and the Vail `d93847a7` archive module at
`vail/archive_crypto/src`. Build with `bash build-vort-peer.sh /path/to/vort`,
then run `python3 vort-peer.py --cpu 14 --rounds 18 --output results`.
Use the `tests/benches` inputs from image-png `4ab5484` and the harnessz
statistics worker used by the [preceding split-IDAT gate](../png-idat-windows-20261223/README.md).
Zev is a dependency of this benchmark consumer. Vort's package keeps its
existing dependency list. [Replay scripts, worker and tests](replay.tar.gz)
