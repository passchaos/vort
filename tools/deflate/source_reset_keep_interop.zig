//! Check raw callback streams against libz's history-preserving resets.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Encoder = codec.RawDeflateSourceEncoder;
const Decoder = codec.RawDeflateSourceDecoder;
const write_params = @typeInfo(@TypeOf(Encoder.writeSource)).@"fn".params;
const Source = write_params[1].type.?;
const Sink = write_params[3].type.?;

const first_len = 16 * 1024;
const next_len = 1024;
const input_offset: u64 = (1 << 33) + 19;
const output_offset: u64 = (1 << 34) + 27;
const read_limit = 41;
const write_limit = 31;
const WireSizes = struct { first: usize, next: usize };

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer) !void {
    var plain: [first_len + next_len]u8 = undefined;
    var random: u32 = 1;
    for (plain[0..first_len]) |*byte| {
        random = random *% 1664525 +% 1013904223;
        byte.* = @truncate(random >> 24);
    }
    // Repeating the high-entropy suffix gives each encoder a match in the prior stream.
    @memcpy(plain[first_len..], plain[first_len - next_len .. first_len]);

    var wire: [plain.len + 1024]u8 = undefined;
    const libz = try checkReferenceEncoder(&plain, &wire);
    const vort = try checkVortEncoder(allocator, &plain, &wire);
    try writer.print(
        "deflate_source_reset_keep_interop_ok zlib={s} retained={d} next_plain={d} libz_wire={d}/{d} vort_wire={d}/{d} history_controls=2 sink_retries=1\n",
        .{ std.mem.span(C.zlibVersion()), first_len, next_len, libz.first, libz.next, vort.first, vort.next },
    );
}

fn checkReferenceEncoder(plain: []const u8, wire: []u8) !WireSizes {
    var encoder: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&encoder, 6, C.Z_DEFLATED, reference.bits(.raw), 8, C.Z_DEFAULT_STRATEGY, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&encoder);

    const first = try encodeReference(&encoder, plain[0..first_len], wire);
    if (C.deflateResetKeep(&encoder) != C.Z_OK or encoder.total_in != 0 or encoder.total_out != 0)
        return error.LibzDeflateResetKeep;
    const next = try encodeReference(&encoder, plain[first_len..], wire[first..]);

    var input: Input = .{ .bytes = wire[0 .. first + next] };
    var decoded: [first_len + next_len]u8 = undefined;
    var output: Output = .{ .bytes = &decoded };
    var history: [codec.RawDeflateIncrementalFixedLiteralDecoder.required_history_len]u8 = undefined;
    var scratch: [61]u8 = undefined;
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .max_output_len = first_len,
        .expected_output_len = first_len,
    }, &history, &scratch);

    // The first range includes the next stream. Restart at the returned boundary.
    const first_result = try decoder.pump(input.source(), output.sink());
    try checkDecodeProgress(first_result, input_offset, first, output_offset, first_len);
    if (input.short_reads == 0 or output.short_writes == 0) return error.MissingSourceResetKeepShortCallbacks;

    input = .{ .bytes = wire[first..][0..next], .offset = first_result.next_input_offset };
    const next_options: Decoder.Options = .{
        .input_offset = first_result.next_input_offset,
        .input_len = next,
        .output_offset = first_result.next_output_offset,
        .max_output_len = next_len,
        .expected_output_len = next_len,
    };
    try decoder.nextStreamKeepHistory(next_options);
    const reset = decoder.snapshot();
    if (reset.done or reset.input_read != 0 or reset.decoded_output != 0 or reset.output_written != 0 or
        reset.buffered_input != 0 or reset.pending_output != 0) return error.VortSourceInflateResetKeep;

    output.fail_next = true;
    if (decoder.pump(input.source(), output.sink())) |_| {
        return error.MissingSourceResetKeepSinkFailure;
    } else |err| {
        if (err != error.SinkWriteFailed) return err;
    }
    const blocked = decoder.snapshot();
    if (output.fail_next or output.written != first_len or blocked.done or blocked.output_written != 0 or blocked.pending_output == 0)
        return error.VortSourceInflateSinkRetry;
    const next_result = try decoder.pump(input.source(), output.sink());
    try checkDecodeProgress(next_result, next_options.input_offset, next, next_options.output_offset, next_len);
    if (input.delivered != next or output.written != plain.len or !std.mem.eql(u8, &decoded, plain))
        return error.VortSourceInflatePlaintext;

    input.delivered = 0;
    output = .{ .bytes = decoded[first_len..], .offset = next_options.output_offset };
    var fresh = try Decoder.init(next_options, &history, &scratch);
    if (fresh.pump(input.source(), output.sink())) |_| {
        return error.VortSourceAcceptedContinuationWithoutHistory;
    } else |err| {
        if (err != error.InvalidMatch) return err;
    }
    return .{ .first = first, .next = next };
}

fn checkVortEncoder(allocator: std.mem.Allocator, plain: []const u8, wire: []u8) !WireSizes {
    var input: Input = .{ .bytes = plain };
    var output: Output = .{ .bytes = wire };
    var scratch: [61]u8 = undefined;
    var encoder = try Encoder.init(allocator, .{
        .encode = .{ .block_len = 4096 },
        .expected_input_len = first_len,
        .output_offset = output_offset,
    }, &scratch);
    defer encoder.deinit();

    try encoder.writeSource(input.source(), .{ .offset = input_offset, .len = first_len }, output.sink());
    const first_result = try encoder.finish(output.sink());
    const first = output.written;
    try checkEncodeProgress(first_result, first_len, first, 1);

    try encoder.nextStreamKeepHistory(.{ .block_len = 2048, .max_input_len = next_len }, next_len);
    const reset = encoder.snapshot();
    if (reset.done or reset.stream_count != 1 or reset.input_read != first_len or reset.stream_input != 0 or
        reset.encoded_output != first or reset.output_written != first or reset.buffered_input != 0 or reset.pending_output != 0)
        return error.VortSourceDeflateResetKeep;

    try encoder.writeSource(input.source(), .{ .offset = input_offset + first_len }, output.sink());
    const next_result = try encoder.finish(output.sink());
    try checkEncodeProgress(next_result, plain.len, output.written, 2);
    if (input.delivered != plain.len or input.short_reads == 0 or output.short_writes == 0)
        return error.MissingSourceResetKeepShortCallbacks;

    const next_wire = wire[first..output.written];
    var decoder: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&decoder, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&decoder);
    try decodeReference(&decoder, wire[0..first], plain[0..first_len]);
    if (C.inflateResetKeep(&decoder) != C.Z_OK or decoder.total_in != 0 or decoder.total_out != 0)
        return error.LibzInflateResetKeep;
    try decodeReference(&decoder, next_wire, plain[first_len..]);
    if (try reference.inflate(.raw, next_wire) != .data) return error.LibzAcceptedSourceContinuationWithoutHistory;
    return .{ .first = first, .next = next_wire.len };
}

fn encodeReference(encoder: *C.z_stream, plain: []const u8, wire: []u8) !usize {
    encoder.next_in = @constCast(plain.ptr);
    encoder.avail_in = @intCast(plain.len);
    encoder.next_out = wire.ptr;
    encoder.avail_out = @intCast(wire.len);
    if (C.deflate(encoder, C.Z_FINISH) != C.Z_STREAM_END or encoder.avail_in != 0 or
        encoder.total_in != plain.len or encoder.total_out != wire.len - encoder.avail_out) return error.LibzDeflateProgress;
    return @intCast(encoder.total_out);
}

fn decodeReference(decoder: *C.z_stream, wire: []const u8, plain: []const u8) !void {
    decoder.next_in = @constCast(wire.ptr);
    decoder.avail_in = @intCast(wire.len);
    var produced: usize = 0;
    while (true) {
        const available = decoder.avail_in;
        var output: [53]u8 = undefined;
        decoder.next_out = &output;
        decoder.avail_out = output.len;
        const status = C.inflate(decoder, C.Z_NO_FLUSH);
        const written = output.len - decoder.avail_out;
        if (written > plain.len - produced or !std.mem.eql(u8, output[0..written], plain[produced..][0..written]))
            return error.LibzInflatePlaintext;
        produced += written;
        if (status == C.Z_STREAM_END) {
            if (decoder.avail_in != 0 or decoder.total_in != wire.len or decoder.total_out != plain.len or produced != plain.len)
                return error.LibzInflateProgress;
            return;
        }
        if (status != C.Z_OK or (available == decoder.avail_in and written == 0)) return error.LibzInflate;
    }
}

fn checkDecodeProgress(result: Decoder.Result, source_offset: u64, wire_len: usize, sink_offset: u64, plain_len: usize) !void {
    if (result.input_read != wire_len or result.next_input_offset != source_offset + wire_len or
        result.output_written != plain_len or result.next_output_offset != sink_offset + plain_len)
        return error.VortSourceInflateProgress;
}

fn checkEncodeProgress(result: Encoder.Result, plain_len: usize, wire_len: usize, stream_count: u64) !void {
    if (result.input_read != plain_len or result.output_written != wire_len or
        result.next_output_offset != output_offset + wire_len or result.stream_count != stream_count)
        return error.VortSourceDeflateProgress;
}

const Input = struct {
    bytes: []const u8,
    offset: u64 = input_offset,
    delivered: usize = 0,
    short_reads: usize = 0,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = self.offset + self.bytes.len, .read_at = readAt, .max_read_size = read_limit };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != self.offset + self.delivered or output.len == 0 or output.len > @min(read_limit, self.bytes.len - self.delivered))
            return error.SourceReadFailed;
        const size = @min(output.len, 23);
        @memcpy(output[0..size], self.bytes[self.delivered..][0..size]);
        self.delivered += size;
        self.short_reads += @intFromBool(size < output.len);
        return size;
    }
};

const Output = struct {
    bytes: []u8,
    offset: u64 = output_offset,
    written: usize = 0,
    short_writes: usize = 0,
    fail_next: bool = false,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = write_limit };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (offset != self.offset + self.written or bytes.len == 0 or bytes.len > @min(write_limit, self.bytes.len - self.written))
            return error.SinkWriteFailed;
        if (self.fail_next) {
            self.fail_next = false;
            return error.SinkWriteFailed;
        }
        const size = @min(bytes.len, 11);
        @memcpy(self.bytes[self.written..][0..size], bytes[0..size]);
        self.written += size;
        self.short_writes += @intFromBool(size < bytes.len);
        return size;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};
