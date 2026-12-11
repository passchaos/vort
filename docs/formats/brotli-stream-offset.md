# Independently encoded Brotli stream parts

The stored, planned and static-dictionary incremental encoders accept
`Options.stream_offset`. It is the number of plaintext bytes in all preceding
parts. At offset zero the encoder writes the stream's window header. A positive
offset starts a byte-aligned continuation whose first byte is part of a
meta-block header.

Give every encoder the same window size, format and external dictionaries.
Feed each part, then call `flush()` and drain `step("", output)` until it
returns `need_input`. For the last part call `finish()` and drain to `done`.
Join the resulting compressed slices in order. A flush can add empty metadata
to align a partial byte. An empty final continuation still emits the end marker.
Skip empty leading parts so the first encoded part at offset zero supplies the
stream header.

The planned encoder writes at most two initial plaintext bytes as stored data to
establish the literal context, then uses its usual planner. The encoder only
matches against plaintext it has seen in the current part and any configured
dictionary. It starts with unknown recent distances and learns them through
explicit copies. Dictionary distances use the absolute plaintext position.
This allows independently scheduled parts to share the wire format without
sharing mutable encoder state.

Input counts and limits on each encoder apply to bytes actually supplied.
Offsets use the wide stream counter. After checking the part's input limit,
the encoder checks the absolute position and reports `IntegerOverflow` before
consuming any bytes or publishing output. Select the offset at initialization
or when calling `nextStream`.

`run-br-stream-offset-diff` combines Vort and libbrotli parts in both orders and
checks the joined stream with both decoders. Libbrotli exposes the corresponding
parameter as `BROTLI_PARAM_STREAM_OFFSET`.
[libbrotli offset contract](https://github.com/google/brotli/blob/558fc647cdaf391228d614ca85f711e02e4e583b/c/include/brotli/encode.h#L236-L248)
