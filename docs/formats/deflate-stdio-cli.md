# Raw Deflate and zlib pipes

Use `-` for compressed stdin or binary stdout. Use `./-` to access a file
whose name is a single hyphen.

```sh
vort decode-raw-file - - < data.deflate > data.bin
vort decode-zlib-file input.zz - 1048576 > data.bin
vort decode-zlib-dict-concat-file - data.bin preset.dict 1048576 < members.zz
```

The six file commands share the transport. `decode-raw-file` and
`decode-raw-dict-file` consume one raw Deflate stream. `decode-zlib-file`
and `decode-zlib-dict-file` consume one RFC 1950 stream.
`decode-zlib-concat-file` and `decode-zlib-dict-concat-file` consume all
members and apply the positional decoded-byte limit across the complete
input. Dictionary commands take a named preset file after the output path.
Zlib validates each required DICTID against the configured dictionary.

A pipe uses the public incremental decoder, a 32 KiB history ring and bounded
I/O buffers. Decoded bytes can reach stdout after a sync flush while stdin
is still open. A later truncation, checksum error or excess output fails the
command, and earlier bytes can already have reached the reader. When stdin
feeds a named destination, the CLI replaces the file only after validating
the entire input through EOF. Two named endpoints use the existing one-shot
decoder and print the compressed and decoded sizes.

On a pipe, zlib reads the preset file in chunks, computes its DICTID over
the full contents and retains only its last 32 KiB for every member. Raw
Deflate can read the last 32 KiB directly from a large regular preset file.
Pipe dictionaries can exceed 128 MiB. Two named payload endpoints keep the
one-shot 128 MiB compressed-input and preset-file limits.

`zig build test-deflate-stdio-cli` runs reference zlib data through all six
commands on native and WASI. Gzip pipe behavior is documented separately.
[Gzip standard streams](gzip-stdio-cli.md)
