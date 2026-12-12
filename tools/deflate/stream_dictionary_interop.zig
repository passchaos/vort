//! Cross-decode raw Deflate streams with a dictionary appended between blocks.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const RawDecoder = codec.RawDeflateIncrementalFixedLiteralDecoder;

const old_tail = "XY";
const prefix = "previous-" ++ old_tail;
const dictionary = "0123456789abcdefghijklmnopqrstuvwxyz";
const suffix = old_tail ++ dictionary;
const plain = prefix ++ suffix;

const Stream = struct {
    bytes: []const u8,
    boundary_bits: usize,
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var wire: [2 * plain.len]u8 = undefined;
    var history: [RawDecoder.required_history_len]u8 = undefined;
    const libz = try encodeReference(&wire);
    try decodeVort(libz, &history);
    try decodeReference(libz, .omitted);

    inline for (.{ codec.RawDeflateIncrementalFixedEncoder, codec.RawDeflateIncrementalBestEncoder }) |Encoder| {
        verifyVortEncoder(Encoder, allocator, &wire) catch |err| {
            std.log.err("encoder={s}", .{@typeName(Encoder)});
            return err;
        };
    }
    try out.print(
        "deflate_stream_dictionary_interop_ok zlib={s} vort_to_libz=2 libz_to_vort=1 missing_dictionary=3 nonaligned=3\n",
        .{std.mem.span(C.zlibVersion())},
    );
}

fn verifyVortEncoder(comptime Encoder: type, allocator: std.mem.Allocator, wire: []u8) !void {
    var encoder = Encoder.initExactSize(allocator, .{ .compression = codec.optionsForLevel(.default) }, plain.len);
    defer encoder.deinit();
    const first = try encoder.step(prefix, wire);
    if (first.status != .need_input or first.progress.input_read != prefix.len) return error.VortPrefixProgress;
    var written = first.progress.output_written;

    encoder.blockFlush();
    const flushed = try encoder.step("", wire[written..]);
    if (flushed.status != .need_input or flushed.progress.input_read != 0) return error.VortBlockFlush;
    written += flushed.progress.output_written;
    const before = encoder.snapshot();
    if (before.input_read != prefix.len or before.output_written != written or before.pending_bits == 0 or before.pending_output != 0)
        return error.VortBlockFlush;
    const boundary_bits = written * 8 + before.pending_bits;

    try encoder.appendDictionary(dictionary);
    const after = encoder.snapshot();
    if (after.input_read != before.input_read or after.output_written != before.output_written or
        after.pending_bits != before.pending_bits or after.pending_output != before.pending_output)
        return error.VortDictionaryProgress;

    const second = try encoder.step(suffix, wire[written..]);
    if (second.status != .need_input or second.progress.input_read != suffix.len) return error.VortSuffixProgress;
    written += second.progress.output_written;
    encoder.finish();
    const finished = try encoder.step("", wire[written..]);
    if (finished.status != .done or finished.progress.input_read != 0) return error.VortFinish;
    written += finished.progress.output_written;
    const final = encoder.snapshot();
    if (final.input_read != plain.len or final.output_written != written or final.pending_bits != 0 or final.pending_output != 0)
        return error.VortFinish;

    const vort: Stream = .{ .bytes = wire[0..written], .boundary_bits = boundary_bits };
    try decodeReference(vort, .provided);
    try decodeReference(vort, .omitted);
}

fn encodeReference(wire: []u8) !Stream {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&stream, 6, C.Z_DEFLATED, reference.bits(.raw), 8, C.Z_DEFAULT_STRATEGY, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&stream);

    stream.next_in = @constCast(prefix.ptr);
    stream.avail_in = prefix.len;
    stream.next_out = wire.ptr;
    stream.avail_out = @intCast(wire.len);
    if (C.deflate(&stream, C.Z_BLOCK) != C.Z_OK or stream.avail_in != 0 or stream.avail_out == 0)
        return error.LibzBlockFlush;
    const prefix_bytes = wire.len - stream.avail_out;
    const bits = try referencePendingBits(&stream);
    if (bits == 0 or stream.total_out != prefix_bytes) return error.LibzBlockFlush;

    const before_avail_out = stream.avail_out;
    if (C.deflateSetDictionary(&stream, dictionary.ptr, dictionary.len) != C.Z_OK) return error.LibzDeflateDictionary;
    if (stream.total_out != prefix_bytes or stream.avail_out != before_avail_out or try referencePendingBits(&stream) != bits)
        return error.LibzDictionaryProgress;
    // libz can count dictionary bytes in total_in. Measure the suffix from
    // the counter observed after insertion.
    const suffix_base = stream.total_in;
    stream.next_in = @constCast(suffix.ptr);
    stream.avail_in = suffix.len;
    if (C.deflate(&stream, C.Z_FINISH) != C.Z_STREAM_END or stream.avail_in != 0 or stream.total_in != suffix_base + suffix.len)
        return error.LibzDeflateFinish;
    const wire_len = wire.len - stream.avail_out;
    if (stream.total_out != wire_len) return error.LibzDeflateFinish;
    return .{ .bytes = wire[0..wire_len], .boundary_bits = prefix_bytes * 8 + bits };
}

fn referencePendingBits(stream: *C.z_stream) !usize {
    var pending: c_uint = 0;
    var bits: c_int = 0;
    if (C.deflatePending(stream, &pending, &bits) != C.Z_OK or pending != 0 or bits < 0 or bits >= 8)
        return error.LibzPendingOutput;
    return @intCast(bits);
}

fn decodeReference(wire: Stream, mode: enum { provided, omitted }) !void {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&stream);

    var decoded: [plain.len + 1]u8 = undefined;
    stream.next_in = @constCast(wire.bytes.ptr);
    stream.avail_in = @intCast(wire.bytes.len);
    stream.next_out = &decoded;
    stream.avail_out = decoded.len;
    if (C.inflate(&stream, C.Z_BLOCK) != C.Z_OK or stream.data_type & 0xc0 != 0x80 or stream.total_out != prefix.len or
        !std.mem.eql(u8, decoded[0..prefix.len], prefix)) return error.LibzInflateBoundary;
    const unused_bits: usize = @intCast(stream.data_type & 63);
    const consumed = wire.bytes.len - stream.avail_in;
    if (unused_bits >= 8 or consumed * 8 - unused_bits != wire.boundary_bits) return error.LibzInflateBoundary;

    if (mode == .omitted) {
        // An invalid distance before producing any suffix byte proves it
        // starts with a match. Its first byte, X, occurs only two bytes before
        // the join in the combined history. The minimum match length of
        // three therefore forces this match to reach into the new bytes.
        if (C.inflate(&stream, C.Z_FINISH) != C.Z_DATA_ERROR or stream.total_out != prefix.len)
            return error.LibzMissingCrossBoundaryMatch;
        return;
    }

    if (C.inflateSetDictionary(&stream, dictionary.ptr, dictionary.len) != C.Z_OK)
        return error.LibzInflateDictionary;
    if (C.inflate(&stream, C.Z_FINISH) != C.Z_STREAM_END or stream.avail_in != 0 or stream.total_out != plain.len or
        !std.mem.eql(u8, decoded[0..plain.len], plain)) return error.LibzInflatePlaintext;
}

fn decodeVort(wire: Stream, history: []u8) !void {
    var decoder = try RawDecoder.initWithHistory(.{ .expected_output_len = plain.len, .max_output_len = plain.len }, history);
    var decoded: [plain.len + 1]u8 = undefined;
    const first = try decoder.stepToBlockBoundary(wire.bytes, &decoded);
    if (first.status != .need_input or !first.block_boundary or first.progress.input_read > wire.bytes.len or first.progress.output_written != prefix.len or
        !std.mem.eql(u8, decoded[0..prefix.len], prefix)) return error.VortInflateBoundary;
    const before = decoder.blockBoundaryPosition() orelse return error.VortInflateBoundary;
    if (before.decoded_offset != prefix.len or before.compressed_byte_offset * 8 + before.compressed_bit_offset != wire.boundary_bits)
        return error.VortInflateBoundary;
    const progress = decoder.diagnostics();
    try decoder.appendDictionary(dictionary);
    const after = decoder.blockBoundaryPosition() orelse return error.VortInflateBoundary;
    const appended = decoder.diagnostics();
    if (!std.meta.eql(before, after) or appended.frame_input_read != progress.frame_input_read or appended.output_written != progress.output_written)
        return error.VortInflateDictionaryProgress;

    const rest = wire.bytes[first.progress.input_read..];
    const last = try decoder.step(rest, decoded[prefix.len..]);
    if (last.status != .done or last.progress.input_read != rest.len or last.progress.output_written != suffix.len or
        !std.mem.eql(u8, decoded[0..plain.len], plain)) return error.VortInflatePlaintext;
    try decoder.finish();
    const final = decoder.diagnostics();
    if (final.frame_input_read != wire.bytes.len or final.output_written != plain.len) return error.VortInflatePlaintext;
}
