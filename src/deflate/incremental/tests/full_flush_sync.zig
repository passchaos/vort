const std = @import("std");
const deflate = @import("../../../deflate.zig");
const core = @import("../../../core.zig");
const count = core.stream_count;
const t = std.testing;
const Raw = deflate.RawDeflateIncrementalFixedLiteralDecoder;
const Zlib = deflate.ZlibIncrementalDecoder;
const Gzip = deflate.GzipIncrementalDecoder;
const Auto = deflate.ZlibOrGzipIncrementalDecoder;

// Non-final fixed Huffman header and reserved literal/length code 286.
const corrupt = "\x1a\x03";
const marker = "\x00\x00\xff\xff";
const suffix = "\x01\x02\x00\xfd\xffok";
const zlib_header = "\x78\x9c";
const gzip_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";

fn accepted(decoder: anytype) !usize {
    return count.toLocal(decoder.diagnostics().frame_input_read.?);
}

test "Deflate incremental full-flush sync searches all splits of an accepted marker" {
    const noise = "xxxxxxxx";
    for (0..noise.len + 1) |noise_len| {
        var bytes: [corrupt.len + noise.len + marker.len + suffix.len]u8 = undefined;
        const wire = try std.fmt.bufPrint(&bytes, "{s}{s}{s}{s}", .{ corrupt, noise[0..noise_len], marker, suffix });
        var decoder = Raw.init();
        var output: [2]u8 = undefined;
        try t.expectError(error.InvalidHuffmanCode, decoder.step(wire, &output));
        var offset = try accepted(&decoder);
        try t.expectEqual(@as(usize, 8), offset);
        try t.expectEqual(noise_len >= 6, deflate.findRawDeflateSyncPoint(wire[offset..]) != null);

        var scan = try decoder.syncToFullFlush("");
        try t.expectEqual(@as(usize, 0), scan.input_read);
        try t.expectEqual(noise_len <= 2, scan.found);
        if (!scan.found) {
            try t.expectError(error.InvalidStreamState, decoder.step(wire[offset..], &output));
            try t.expectEqual(offset, try accepted(&decoder));
        }
        while (!scan.found) {
            scan = try decoder.syncToFullFlush(wire[offset..][0..1]);
            try t.expectEqual(@as(usize, 1), scan.input_read);
            offset += scan.input_read;
            try t.expectEqual(offset, try accepted(&decoder));
        }
        const restart = decoder.blockBoundaryPosition().?;
        try t.expectEqual(count.fromLocal(corrupt.len + noise_len + marker.len), restart.compressed_byte_offset);
        try t.expectEqual(@as(u3, 0), restart.compressed_bit_offset);
        try t.expectEqualStrings("", decoder.diagnostics().last_error_name);

        const decoded = try decoder.step(wire[offset..], &output);
        try t.expectEqual(.done, decoded.status);
        try t.expectEqual(wire.len, offset + decoded.progress.input_read);
        try t.expectEqual(@as(usize, 2), decoded.progress.output_written);
        try t.expectEqualStrings("ok", &output);
        try decoder.finish();
    }
}

test "Deflate incremental full-flush sync clears history and keeps the output quota" {
    const wire = "\x00\x01\x00\xfe\xffa" ++ corrupt ++ marker ++ suffix;
    var history: [Raw.required_history_len]u8 = undefined;
    var decoder = try Raw.initWithHistory(.{ .max_output_len = 2 }, &history);
    var output: [3]u8 = @splat(0x55);
    try t.expectError(error.InvalidHuffmanCode, decoder.step(wire, &output));
    try t.expectEqualStrings("aUU", &output);
    try t.expectEqual(@as(usize, 1), decoder.retainedHistoryLen());
    const offset = try accepted(&decoder);
    const scan = try decoder.syncToFullFlush(wire[offset..]);
    try t.expect(scan.found);
    try t.expectEqual(@as(usize, 0), decoder.retainedHistoryLen());
    try t.expectEqual(@as(core.StreamCount, 1), decoder.total_output);
    try t.expectError(error.OutputLimitExceeded, decoder.step(wire[offset + scan.input_read ..], output[1..]));
    try t.expectEqualStrings("aUU", &output);
}

test "Deflate incremental full-flush sync reaches the Deflate64 payload decoder" {
    const D = @import("../../../deflate64.zig").IncrementalDecoder;
    const wire = corrupt ++ marker ++ suffix;
    var decoder = D.init();
    var output: [2]u8 = undefined;
    try t.expectError(error.InvalidHuffmanCode, decoder.step(wire, &output));
    const offset = try accepted(&decoder);
    try t.expectEqual(deflate.DeflateFullFlushSyncResult{ .input_read = 0, .found = true }, try decoder.syncToFullFlush(""));
    const decoded = try decoder.step(wire[offset..], &output);
    try t.expectEqual(.done, decoded.status);
    try t.expectEqual(wire.len, offset + decoded.progress.input_read);
    try t.expectEqualStrings("ok", &output);
}

test "Deflate incremental full-flush sync resumes a cloned prefix and handles counter overflow" {
    const maximum = std.math.maxInt(core.StreamCount);
    var decoder = Raw.init();
    decoder.total_input = maximum - 4;
    const partial = try decoder.syncToFullFlush("\x00\x00\xff");
    try t.expectEqual(deflate.DeflateFullFlushSyncResult{ .input_read = 3, .found = false }, partial);
    var clone: Raw = undefined;
    try decoder.cloneInto(&clone, .{});

    try t.expectError(error.IntegerOverflow, decoder.syncToFullFlush("too far"));
    try t.expectEqual(maximum - 1, decoder.total_input);
    const expected = deflate.DeflateFullFlushSyncResult{ .input_read = 1, .found = true };
    try t.expectEqual(expected, try decoder.syncToFullFlush("\xffunread"));
    try t.expectEqual(expected, try clone.syncToFullFlush("\xff"));
    try t.expectEqual(maximum, decoder.total_input);
    try t.expectEqual(maximum, clone.total_input);

    decoder.reset();
    const state_bytes = std.mem.asBytes(&decoder);
    try t.expectError(error.InvalidBlockPlan, decoder.syncToFullFlush(state_bytes[0..1]));
    try t.expectEqual(@as(core.StreamCount, 0), decoder.total_input);
    _ = try decoder.syncToFullFlush("\x00");
    try t.expectError(error.TruncatedFrame, decoder.finish());
    try t.expectError(error.InvalidStreamState, decoder.syncToFullFlush("\x00\xff\xff"));
}

fn checkWrapper(decoder: anytype, wire: []const u8, marker_in_buffer: bool, checksum_error: bool) !void {
    try t.expectError(error.InvalidStreamState, decoder.syncToFullFlush(wire));
    var output: [2]u8 = undefined;
    try t.expectError(error.InvalidHuffmanCode, decoder.step(wire, &output));
    var offset = try accepted(decoder);
    const buffered = try decoder.syncToFullFlush("");
    try t.expectEqual(marker_in_buffer, buffered.found);
    try t.expectEqual(@as(usize, 0), buffered.input_read);
    if (!buffered.found) {
        const first = try decoder.syncToFullFlush(wire[offset..][0..1]);
        try t.expectEqual(deflate.DeflateFullFlushSyncResult{ .input_read = 1, .found = false }, first);
        offset += first.input_read;
        const last = try decoder.syncToFullFlush(wire[offset..]);
        try t.expectEqual(deflate.DeflateFullFlushSyncResult{ .input_read = 1, .found = true }, last);
        offset += last.input_read;
    }
    try t.expectEqual(offset, try accepted(decoder));
    if (checksum_error) {
        try t.expectError(error.ChecksumMismatch, decoder.step(wire[offset..], &output));
    } else {
        const decoded = try decoder.step(wire[offset..], &output);
        try t.expectEqual(.done, decoded.status);
        try t.expectEqual(wire.len, offset + decoded.progress.input_read);
        try t.expectEqual(@as(usize, 2), decoded.progress.output_written);
        try decoder.finish();
    }
    try t.expectEqualStrings("ok", &output);
    try t.expectEqual(wire.len, try accepted(decoder));
}

test "Deflate incremental full-flush sync honors zlib and gzip footer policies through auto detection" {
    const zlib_wire = zlib_header ++ corrupt ++ marker ++ suffix ++ "\x00\x00\x00\x00";
    const gzip_wire = gzip_header ++ corrupt ++ "junk" ++ marker ++ suffix ++ "\x00" ** 8;
    var history: [Raw.required_history_len]u8 = undefined;
    var zlib = try Zlib.init(.{ .ignore_adler = true }, &history);
    try checkWrapper(&zlib, zlib_wire, true, false);
    var gzip = try Gzip.init(.{ .ignore_crc32 = true, .ignore_isize = true }, &history);
    try checkWrapper(&gzip, gzip_wire, false, false);

    var auto = try Auto.init(.{}, &history);
    try checkWrapper(&auto, zlib_wire, true, true);
    auto.reset();
    try checkWrapper(&auto, gzip_wire, false, true);
}

// A dynamic block whose one-bit length and distance codes request a distance
// before the beginning of history. At the failure, the reservoir owns the
// marker, the two-byte final fixed block, and one byte beyond EOB.
const bad_distance = "\x0c\xc0\x81\x08\x00\x00\x00\x00\x20\x7f\xeb\x3f";
const recovered_empty = bad_distance ++ marker ++ "\x03\x00";

fn checkBufferedFooter(decoder: anytype, comptime header: []const u8, comptime footer: []const u8) !void {
    const wire = header ++ recovered_empty ++ footer;
    var output: [1]u8 = undefined;
    try t.expectError(error.InvalidMatch, decoder.step(wire, &output));
    const offset = try accepted(decoder);
    try t.expectEqual(header.len + recovered_empty.len + 1, offset);
    try t.expect((try decoder.syncToFullFlush("")).found);
    const before_footer = try decoder.step("", &.{});
    try t.expectEqual(.need_input, before_footer.status);
    const position = decoder.raw.blockBoundaryPosition().?;
    try t.expectEqual(count.fromLocal(bad_distance.len + marker.len + 1), position.compressed_byte_offset);
    try t.expectEqual(@as(u3, 2), position.compressed_bit_offset);
    const complete = try decoder.step(wire[offset..], &.{});
    try t.expectEqual(footer.len - 1, complete.progress.input_read);
    try t.expectEqual(.done, complete.status);
    try t.expectEqual(wire.len, try accepted(decoder));
}

test "Deflate incremental full-flush sync preserves an accepted byte after final EOB" {
    var history: [Raw.required_history_len]u8 = undefined;
    const wire = recovered_empty ++ "\xaa\xbb";
    for ([_]bool{ false, true }) |allow_trailing_data| {
        var raw = try Raw.initWithHistory(.{ .allow_trailing_data = allow_trailing_data }, &history);
        var output: [2]u8 = @splat(0x55);
        try t.expectError(error.InvalidMatch, raw.step(wire, &output));
        const offset = try accepted(&raw);
        try t.expectEqual(recovered_empty.len + 1, offset);
        try t.expect((try raw.syncToFullFlush("")).found);
        try t.expectError(error.InvalidStreamState, raw.copyTrailingInput(&output));
        if (allow_trailing_data) {
            const complete = try raw.step(wire[offset..], &output);
            try t.expectEqual(.done, complete.status);
            try t.expectEqual(@as(usize, 0), complete.progress.input_read);
            try t.expectError(error.OutputTooSmall, raw.copyTrailingInput(&.{}));
            try t.expectEqualSlices(u8, "\xaa", try raw.copyTrailingInput(&output));
            try t.expectEqual(@as(u8, 0x55), output[1]);
            try t.expectEqualSlices(u8, "\xbb", wire[offset..]);
            try t.expectEqual(offset, try accepted(&raw));
        } else {
            try t.expectError(error.TrailingData, raw.step("", &output));
        }
    }
    var zlib = try Zlib.init(.{}, &history);
    try checkBufferedFooter(&zlib, zlib_header, "\x00\x00\x00\x01");
    var gzip = try Gzip.init(.{}, &history);
    try checkBufferedFooter(&gzip, gzip_header, "\x00" ** 8);
}
