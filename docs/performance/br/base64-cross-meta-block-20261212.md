# Brotli Base64 continuation on public HTML and CSS

The fixtures are distributed HTML and CSS. SHA-256 binds the bytes used by
the test. The region count uses the encoder's 2,048-byte minimum and leaves
padding outside the region.

| Local fixture name | Bytes | Regions | SHA-256 | Source |
| --- | ---: | ---: | --- | --- |
| `fontawesome-jsweb.css` | 559,608 | 3 | `387b90f30637f926f9d1e9785abfa1b40049e8826c4409daf905f2a17be4ed58` | [Font Awesome Base64 package 2.4.2](https://cdn.jsdelivr.net/npm/@jsweb/font-awesome-base64@2.4.2/fa-all.css) |
| `rpubs-diamonds.html` | 1,280,994 | 14 | `f6bd2df22d88ac77dfb28d818842778da41f3a309fc7ed2a906899080934d0f0` | [RPubs publication](https://rpubs.com/MM03/1478252) · [HTML object](https://rstudio-pubs-static.s3.amazonaws.com/1478252_727b351bc13d4adda5468c5a9477bed1.html) |
| `video-js.min.css` | 47,341 | 1 | `4b54c38247b63ea52ae39c07e8bd903d2593eac3c27ce82e460f7bea70b2b9d5` | [Video.js 8.21.1](https://cdn.jsdelivr.net/npm/video.js@8.21.1/dist/video-js.min.css) |
| `jquery-ui.min.css` | 32,146 | 1 | `76aa6b04887eb0ac9045379249031770d39f3334f2c3f46b2af1112299a46570` | [jQuery UI 1.13.3](https://cdn.jsdelivr.net/npm/jquery-ui-dist@1.13.3/jquery-ui.min.css) |
| `downcute.html` | 41,535 | 2 | `a88431e693d49c60359d41802eba1d0876b1d5d24d5347f1273952618b9f7fe2` | [rmdformats Downcute demo](https://raw.githubusercontent.com/juba/rmdformats/34b89c4ab7680f4c2a1912314f7da232d5c35a07/articles/examples/downcute.html) |
| `bootstrap.min.css` | 232,803 | 0 | `3c8f27e6009ccfd710a905e6dcf12d0ee3c6f2ac7da05b0572d3e0d12e736fc8` | [Bootstrap 5.3.3](https://cdn.jsdelivr.net/npm/bootstrap@5.3.3/dist/css/bootstrap.min.css) |

Download the listed bytes with `Accept-Encoding: identity` and check them
with `sha256sum`. The RPubs row identifies a deployment object by its
observed SHA-256, since the host can replace an object. The fonts in
Font Awesome and the PNGs in the report span several 64 KiB boundaries.

Run with q5, window 16 and explicit 16 KiB or 64 KiB plaintext pieces.
The Vort rows use a fixed meta-block target. libbrotli flushes each
nonfinal piece, so its sizes include flush padding and its own meta-block
decisions. Both sides use a 2,048-byte threshold and up to 16 eligible
regions. The reference is libbrotli 1.2.0 built from
`558fc647cdaf391228d614ca85f711e02e4e583b`.

| Fixture | Target KiB | Vort disabled | Vort per block | Vort across blocks | libbrotli disabled | libbrotli enabled | Vort incremental requested peak |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Font Awesome | 16 | 321,614 | 321,414 | 321,165 | 320,909 | 320,947 | 3,328,321 |
| Font Awesome | 64 | 320,376 | 320,213 | 319,603 | 320,504 | 320,403 | 8,264,279 |
| Diamonds | 16 | 634,511 | 634,209 | 633,997 | 638,002 | 648,472 | 3,913,207 |
| Diamonds | 64 | 634,517 | 634,280 | 633,991 | 636,626 | 677,186 | 9,767,164 |
| Video.js | 16 | 11,885 | 11,809 | 11,809 | 11,648 | 11,677 | 2,493,391 |
| Video.js | 64 | 11,859 | 11,611 | 11,611 | 11,660 | 11,651 | 4,198,460 |
| jQuery UI | 16 | 7,588 | 7,505 | 7,505 | 7,331 | 7,331 | 2,351,972 |
| jQuery UI | 64 | 7,540 | 7,461 | 7,461 | 7,330 | 7,330 | 2,869,367 |
| Downcute | 16 | 11,332 | 11,140 | 11,140 | 10,831 | 10,894 | 2,480,453 |
| Downcute | 64 | 11,492 | 11,355 | 11,355 | 10,995 | 11,034 | 3,944,534 |
| Bootstrap | 16 | 29,099 | 29,099 | 29,099 | 28,611 | 28,611 | 2,626,015 |
| Bootstrap | 64 | 28,772 | 28,772 | 28,772 | 28,304 | 28,304 | 5,599,576 |

The five encoder configurations in every row decoded byte for byte with
the other implementation. Vort's incremental output also matched its
fixed-block output with continuation enabled. The 16 KiB Font Awesome
row was replayed at its exact 3,328,321-byte total requested heap limit.
The replay kept identical wire bytes. A limit of 3,328,320 bytes returned
`WorkingMemoryLimitExceeded`. Caller-owned input and output are outside
that budget.

```sh
zig build -j2 -Doptimize=ReleaseFast run-br-base64-diff -- \
  --libbrotli-encoder "$brotli_ref/libbrotlienc.so.1.2.0" \
  --libbrotli-decoder "$brotli_ref/libbrotlidec.so.1.2.0" \
  --libbrotli-common "$brotli_ref/libbrotlicommon.so.1.2.0" \
  --block-log 14 --block-log 16 \
  --file "$brotli_corpus/fontawesome-jsweb.css" \
  --file "$brotli_corpus/rpubs-diamonds.html" \
  --file "$brotli_corpus/video-js.min.css" \
  --file "$brotli_corpus/jquery-ui.min.css" \
  --file "$brotli_corpus/downcute.html" \
  --file "$brotli_corpus/bootstrap.min.css"
```
