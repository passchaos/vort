//! Cross-check independent raw streams that share the previous stream's history.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const RawDecoder = codec.RawDeflateIncrementalFixedLiteralDecoder;

const encode_input_chunk = 127;
const decode_input_chunk = 3;
const output_chunk = 7;
const WireSizes = struct { first: usize, next: usize };

pub fn main(init: std.process.Init) !void {
    var first: [16 * 1024]u8 = undefined;
    var random: u32 = 1;
    for (&first) |*byte| {
        random = random *% 1664525 +% 1013904223;
        byte.* = @truncate(random >> 24);
    }
    const next = first[first.len - 1024 ..];
    const libz = try checkReferenceEncoder(init.gpa, &first, next);
    const fixed = try checkVortEncoder(codec.RawDeflateIncrementalFixedEncoder, init.gpa, &first, next);
    const best = try checkVortEncoder(codec.RawDeflateIncrementalBestEncoder, init.gpa, &first, next);

    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try @import("source_reset_keep_interop.zig").verify(init.gpa, &stdout.interface);
    try stdout.interface.print(
        "deflate_reset_keep_interop_ok zlib={s} retained={d} next_plain={d} input_chunk={d} output_chunk={d} libz_wire={d}/{d} fixed_wire={d}/{d} best_wire={d}/{d} reset_controls=3\n",
        .{ std.mem.span(C.zlibVersion()), first.len, next.len, decode_input_chunk, output_chunk, libz.first, libz.next, fixed.first, fixed.next, best.first, best.next },
    );
    try stdout.interface.flush();
}

fn checkReferenceEncoder(allocator: std.mem.Allocator, first: []const u8, next: []const u8) !WireSizes {
    var encoder: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&encoder, 6, C.Z_DEFLATED, reference.bits(.raw), 8, C.Z_DEFAULT_STRATEGY, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&encoder);

    const first_wire = try encodeReference(allocator, &encoder, first);
    defer allocator.free(first_wire);
    if (C.deflateResetKeep(&encoder) != C.Z_OK or encoder.total_in != 0 or encoder.total_out != 0)
        return error.LibzDeflateResetKeep;
    const next_wire = try encodeReference(allocator, &encoder, next);
    defer allocator.free(next_wire);

    var history: [RawDecoder.required_history_len]u8 = undefined;
    var decoder = try RawDecoder.initWithHistory(.{ .expected_output_len = first.len }, &history);
    try decodeVort(&decoder, first_wire, first);
    decoder.resetKeepHistoryWithOptions(.{ .max_output_len = next.len, .expected_output_len = next.len });
    const reset_state = decoder.diagnostics();
    if (reset_state.frame_input_read != 0 or reset_state.output_written != 0) return error.VortInflateResetKeep;
    var saved: [RawDecoder.required_history_len]u8 = undefined;
    const retained = try decoder.copyHistory(&saved);
    if (!std.mem.eql(u8, retained, first)) return error.VortRetainedHistory;
    try decodeVort(&decoder, next_wire, next);

    decoder.reset();
    if (decodeVort(&decoder, next_wire, next)) |_| {
        return error.VortAcceptedContinuationWithoutHistory;
    } else |err| {
        if (err != error.InvalidMatch) return err;
    }
    return .{ .first = first_wire.len, .next = next_wire.len };
}

fn encodeReference(allocator: std.mem.Allocator, encoder: *C.z_stream, plain: []const u8) ![]u8 {
    encoder.next_in = @constCast(plain.ptr);
    encoder.avail_in = @intCast(plain.len);
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    while (true) {
        var output: [output_chunk]u8 = undefined;
        encoder.next_out = &output;
        encoder.avail_out = output.len;
        const status = C.deflate(encoder, C.Z_FINISH);
        const written = output.len - encoder.avail_out;
        try wire.appendSlice(allocator, output[0..written]);
        if (status == C.Z_STREAM_END) {
            if (encoder.avail_in != 0 or encoder.total_in != plain.len or encoder.total_out != wire.items.len)
                return error.LibzDeflateProgress;
            return wire.toOwnedSlice(allocator);
        }
        if (status != C.Z_OK or written == 0) return error.LibzDeflate;
    }
}

fn decodeVort(decoder: *RawDecoder, wire: []const u8, plain: []const u8) !void {
    var consumed: usize = 0;
    var produced: usize = 0;
    while (true) {
        const input = wire[consumed..][0..@min(decode_input_chunk, wire.len - consumed)];
        var output: [output_chunk]u8 = undefined;
        const step = try decoder.step(input, &output);
        const read = step.progress.input_read;
        const written = step.progress.output_written;
        if (read > input.len or written > output.len or written > plain.len - produced)
            return error.VortInflateProgress;
        if (!std.mem.eql(u8, output[0..written], plain[produced..][0..written])) return error.VortPlaintext;
        consumed += read;
        produced += written;
        if (step.status == .done) {
            const state = decoder.diagnostics();
            if (consumed != wire.len or produced != plain.len or state.frame_input_read != consumed or state.output_written != produced)
                return error.VortInflateProgress;
            try decoder.finish();
            return;
        }
        if (read == 0 and written == 0) return error.VortInflateNoProgress;
    }
}

fn checkVortEncoder(comptime Encoder: type, allocator: std.mem.Allocator, first: []const u8, next: []const u8) !WireSizes {
    const options: Encoder.Options = .{ .block_len = 4096, .compression = codec.optionsForLevel(.default) };
    const best = Encoder == codec.RawDeflateIncrementalBestEncoder;
    var encoder = if (best) Encoder.initExactSize(allocator, options, first.len) else Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();
    const first_wire = try encodeVort(&encoder, allocator, first);
    defer allocator.free(first_wire);
    if (best) {
        var next_options = options;
        next_options.max_input_len = next.len;
        encoder.resetKeepHistoryWithOptions(next_options, next.len);
    } else {
        encoder.resetKeepHistory();
    }
    const reset_state = encoder.snapshot();
    if (reset_state.input_read != 0 or reset_state.output_written != 0) return error.VortDeflateResetKeep;
    const next_wire = try encodeVort(&encoder, allocator, next);
    defer allocator.free(next_wire);

    var decoder: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&decoder, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&decoder);
    if ((try decodeReference(&decoder, first_wire, first)) != .complete) return error.LibzFirstStream;
    if (C.inflateResetKeep(&decoder) != C.Z_OK or decoder.total_in != 0 or decoder.total_out != 0)
        return error.LibzInflateResetKeep;
    var saved: [RawDecoder.required_history_len]u8 = undefined;
    var saved_len: c_uint = 0;
    if (C.inflateGetDictionary(&decoder, &saved, &saved_len) != C.Z_OK or saved_len != first.len or
        !std.mem.eql(u8, saved[0..saved_len], first)) return error.LibzRetainedHistory;
    if ((try decodeReference(&decoder, next_wire, next)) != .complete) return error.LibzContinuation;

    if (C.inflateReset(&decoder) != C.Z_OK) return error.LibzInflateReset;
    if ((try decodeReference(&decoder, next_wire, next)) != .data) return error.LibzAcceptedContinuationWithoutHistory;
    return .{ .first = first_wire.len, .next = next_wire.len };
}

fn encodeVort(encoder: anytype, allocator: std.mem.Allocator, plain: []const u8) ![]u8 {
    var consumed: usize = 0;
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    while (true) {
        const input = plain[consumed..][0..@min(encode_input_chunk, plain.len - consumed)];
        if (input.len == 0) encoder.finish();
        var output: [output_chunk]u8 = undefined;
        const step = try encoder.step(input, &output);
        const read = step.progress.input_read;
        const written = step.progress.output_written;
        if (read > input.len or written > output.len) return error.VortDeflateProgress;
        consumed += read;
        try wire.appendSlice(allocator, output[0..written]);
        if (step.status == .done) {
            const state = encoder.snapshot();
            if (consumed != plain.len or state.input_read != consumed or state.output_written != wire.items.len)
                return error.VortDeflateProgress;
            return wire.toOwnedSlice(allocator);
        }
        if (read == 0 and written == 0) return error.VortDeflateNoProgress;
    }
}

fn decodeReference(decoder: *C.z_stream, wire: []const u8, plain: []const u8) !reference.Verdict {
    var consumed: usize = 0;
    var produced: usize = 0;
    while (true) {
        const input = wire[consumed..][0..@min(decode_input_chunk, wire.len - consumed)];
        var output: [output_chunk]u8 = undefined;
        decoder.next_in = @constCast(input.ptr);
        decoder.avail_in = @intCast(input.len);
        decoder.next_out = &output;
        decoder.avail_out = output.len;
        const status = C.inflate(decoder, C.Z_NO_FLUSH);
        if (status == C.Z_DATA_ERROR) return .data;
        if (status != C.Z_OK and status != C.Z_STREAM_END) return error.LibzInflate;
        const read = input.len - decoder.avail_in;
        const written = output.len - decoder.avail_out;
        if (written > plain.len - produced) return error.LibzInflateProgress;
        if (!std.mem.eql(u8, output[0..written], plain[produced..][0..written])) return error.LibzPlaintext;
        consumed += read;
        produced += written;
        if (status == C.Z_STREAM_END) {
            if (consumed != wire.len or produced != plain.len or decoder.total_in != consumed or decoder.total_out != produced)
                return error.LibzInflateProgress;
            return .complete;
        }
        if (read == 0 and written == 0) return error.LibzInflateNoProgress;
    }
}
