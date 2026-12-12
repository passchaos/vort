const std = @import("std");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;

const input_base: u64 = (1 << 32) + 19;
const output_base: u64 = (1 << 33) + 27;
// Nonfinal fixed block with literals XYZ followed by reserved symbol 286.
const corrupt = "\x8a\x88\x8c\x1a\x03";
const marker = "\x00\x00\xff\xff";
const suffix = "\x01\x02\x00\xfd\xffok";
const payload = corrupt ++ marker ++ suffix;
const zlib_header = "\x78\x9c";
const gzip_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const zlib_wire = zlib_header ++ payload ++ "\x00" ** 4;
const gzip_wire = gzip_header ++ payload ++ "\x00" ** 4 ++ "\x05\x00\x00\x00";

const Io = struct {
    input: []const u8,
    output: []u8,
    read_pos: usize = 0,
    write_pos: usize = 0,
    fail_read_at: ?usize = null,
    fail_write_at: ?usize = null,

    fn source(self: *Io, quantum: usize) Source {
        return .{ .context = self, .len = input_base + self.input.len, .read_at = readAt, .max_read_size = quantum };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn readAt(context: *anyopaque, offset: u64, bytes: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(context));
        if (offset != input_base + self.read_pos or bytes.len == 0 or bytes.len > self.input.len - self.read_pos)
            return error.SourceReadFailed;
        if (self.fail_read_at == self.read_pos) {
            self.fail_read_at = null;
            return error.SourceReadFailed;
        }
        @memcpy(bytes, self.input[self.read_pos..][0..bytes.len]);
        self.read_pos += bytes.len;
        return bytes.len;
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(context));
        if (offset != output_base + self.write_pos or bytes.len == 0 or bytes.len > self.output.len - self.write_pos)
            return error.SinkWriteFailed;
        if (self.fail_write_at == self.write_pos) {
            self.fail_write_at = null;
            return error.SinkWriteFailed;
        }
        self.output[self.write_pos] = bytes[0];
        self.write_pos += 1;
        return 1;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn contracts(comptime D: type) !void {
    const Deflate64 = @import("../../deflate64.zig");
    const Window = D.RawDeflateIncrementalFixedLiteralDecoder.required_history_len;
    try retryRecovery(D.RawDeflateSourceDecoder, Window);
    try retryRecovery(Deflate64.SourceDecoder, Deflate64.IncrementalDecoder.required_history_len);
    try bufferedMarker(D.RawDeflateSourceDecoder, Window);
    try rangeAndQuota(D.RawDeflateSourceDecoder, Window);

    try wrapped(D.ZlibSourceDecoder, Window, zlib_wire, zlib_header.len, .{}, error.ChecksumMismatch);
    try wrapped(D.ZlibSourceDecoder, Window, zlib_wire, zlib_header.len, .{ .ignore_adler = true }, null);
    try wrapped(D.GzipSourceDecoder, Window, gzip_wire, gzip_header.len, .{}, error.ChecksumMismatch);
    try wrapped(D.GzipSourceDecoder, Window, gzip_wire, gzip_header.len, .{ .ignore_crc32 = true }, null);
    try wrapped(D.ZlibOrGzipSourceDecoder, Window, zlib_wire, zlib_header.len, .{ .ignore_zlib_adler = true }, null);
    try wrapped(D.ZlibOrGzipSourceDecoder, Window, gzip_wire, gzip_header.len, .{ .ignore_gzip_crc32 = true }, null);

    const Verified = D.GzipVerifiedSourceDecoder;
    try t.expect(!@hasDecl(Verified, "syncToFullFlush"));
    var history: [Window]u8 = undefined;
    var scratch: [gzip_wire.len]u8 = undefined;
    var member_scratch: [32]u8 = undefined;
    var output: [5]u8 = @splat(0xa5);
    var io = Io{ .input = gzip_wire, .output = &output };
    var decoder = try Verified.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch, &member_scratch);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(io.source(scratch.len), io.sink()));
    try t.expectEqual(@as(usize, 0), io.write_pos);
    try t.expectEqual(@as(?Verified.MemberCheckpoint, null), decoder.checkpoint());
}

fn retryRecovery(comptime Decoder: type, comptime window: usize) !void {
    var history: [window]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var output: [5]u8 = @splat(0xa5);
    var io = Io{ .input = payload, .output = &output, .fail_write_at = 1, .fail_read_at = corrupt.len + 2 };
    const sink = io.sink();
    const initial = io.source(corrupt.len);
    const source = io.source(1);
    var decoder = try Decoder.init(.{
        .input_offset = input_base,
        .output_offset = output_base,
        .max_output_len = output.len,
        .expected_output_len = output.len,
    }, &history, &scratch);

    try t.expectError(error.InvalidStreamState, decoder.syncToFullFlush(initial, sink));
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(initial, sink));
    try t.expectEqual(@as(u64, 3), decoder.snapshot().decoded_output);
    try t.expectEqual(@as(u64, 0), decoder.snapshot().output_written);
    try t.expectError(error.SinkWriteFailed, decoder.syncToFullFlush(source, sink));
    try t.expectEqual(@as(usize, corrupt.len), io.read_pos);
    try t.expectEqual(@as(usize, 1), io.write_pos);
    try t.expectEqual(@as(usize, 2), decoder.snapshot().pending_output);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(source, sink));

    try t.expectError(error.SourceReadFailed, decoder.syncToFullFlush(source, sink));
    try t.expectEqual(@as(usize, corrupt.len + 2), io.read_pos);
    try t.expectEqual(@as(u64, corrupt.len + 2), decoder.snapshot().input_read);
    try t.expectEqualStrings("XYZ", output[0..3]);
    const point = try decoder.syncToFullFlush(source, sink);
    try t.expectEqual(Decoder.RecoveryPoint{
        .marker_end_offset = input_base + corrupt.len + marker.len,
        .next_output_offset = output_base + 3,
    }, point);
    try t.expectEqual(@as(usize, 0), decoder.raw.retainedHistoryLen());
    try t.expectEqual(@as(u64, input_base + payload.len), (try decoder.pump(source, sink)).next_input_offset);
    try t.expectEqualStrings("XYZok", &output);
}

fn bufferedMarker(comptime Decoder: type, comptime window: usize) !void {
    // The bad dynamic match leaves the complete marker, the final block, and
    // one trailing byte in the bit reservoir when the first step errors.
    const malformed_match = "\x0c\xc0\x81\x08\x00\x00\x00\x00\x20\x7f\xeb\x3f";
    const stream = malformed_match ++ marker ++ "\x03\x00";
    const wire = stream ++ "tail";
    var history: [window]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [1]u8 = @splat(0xa5);
    var io = Io{ .input = wire, .output = &output };
    var decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);
    const source = io.source(scratch.len);
    try t.expectError(error.InvalidMatch, decoder.pump(source, io.sink()));
    const accepted = decoder.snapshot().input_read;
    const point = try decoder.syncToFullFlush(source, io.sink());
    try t.expectEqual(@as(u64, input_base + malformed_match.len + marker.len), point.marker_end_offset);
    try t.expect(accepted > point.marker_end_offset - input_base);
    try t.expectEqual(accepted, decoder.snapshot().input_read);
    try t.expectEqual(@as(u64, input_base + stream.len), (try decoder.pump(source, io.sink())).next_input_offset);
    try t.expectEqual(@as(usize, 0), io.write_pos);
}

fn rangeAndQuota(comptime Decoder: type, comptime window: usize) !void {
    var history: [window]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var output: [5]u8 = @splat(0xa5);
    var io = Io{ .input = payload, .output = &output };
    var decoder = try Decoder.init(.{ .input_offset = input_base, .input_len = corrupt.len + 3, .output_offset = output_base }, &history, &scratch);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(io.source(scratch.len), io.sink()));
    try t.expectError(error.TruncatedFrame, decoder.syncToFullFlush(io.source(scratch.len), io.sink()));
    try t.expectEqual(@as(usize, corrupt.len + 3), io.read_pos);
    try t.expectEqualStrings("XYZ", output[0..io.write_pos]);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(io.source(scratch.len), io.sink()));

    io = .{ .input = payload, .output = &output };
    decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base, .max_output_len = 4 }, &history, &scratch);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(io.source(scratch.len), io.sink()));
    _ = try decoder.syncToFullFlush(io.source(scratch.len), io.sink());
    try t.expectError(error.OutputLimitExceeded, decoder.pump(io.source(scratch.len), io.sink()));
    try t.expectError(error.InvalidStreamState, decoder.syncToFullFlush(io.source(scratch.len), io.sink()));
    try t.expectEqual(@as(usize, 3), io.write_pos);
}

fn wrapped(comptime Decoder: type, comptime window: usize, comptime wire: []const u8, header_len: usize, options: @FieldType(Decoder.Options, "decode"), footer_error: ?Decoder.Error) !void {
    var history: [window]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [5]u8 = @splat(0xa5);
    var io = Io{ .input = wire, .output = &output };
    const source = io.source(scratch.len);
    var decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base, .decode = options }, &history, &scratch);
    try t.expectError(error.InvalidHuffmanCode, decoder.pump(source, io.sink()));
    try t.expectEqual(@as(usize, 0), io.write_pos);
    const point = try decoder.syncToFullFlush(source, io.sink());
    try t.expectEqual(@as(u64, input_base + header_len + corrupt.len + marker.len), point.marker_end_offset);
    try t.expectEqual(@as(u64, output_base + 3), point.next_output_offset);
    if (footer_error) |err| {
        try t.expectError(err, decoder.pump(source, io.sink()));
        try t.expectError(error.InvalidStreamState, decoder.syncToFullFlush(source, io.sink()));
    } else {
        try t.expectEqual(@as(u64, input_base + wire.len), (try decoder.pump(source, io.sink())).next_input_offset);
    }
    try t.expectEqualStrings("XYZok", &output);
}
