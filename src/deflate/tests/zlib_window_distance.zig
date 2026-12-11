const std = @import("std");
const fixtures = @import("../incremental/tests/rolling_semantic/fixtures.zig");
const checksum = @import("../../checksum.zig");
const Adler32 = checksum.Adler32;
const Count = @import("../../core.zig").StreamCount;
const t = std.testing;
const a = t.allocator;
const sentinel = 0xa5;

fn member(fixture: fixtures.Fixture, bits: u4, dictionary: ?[]const u8) ![]u8 {
    const header_len: usize = if (dictionary != null) 6 else 2;
    const result = try a.alloc(u8, header_len + fixture.body_len + 4);
    const cmf = (@as(u8, bits - 8) << 4) | 8;
    const flags: u8 = if (dictionary != null) 0x20 else 0;
    const base = (@as(u16, cmf) << 8) | flags;
    result[0..2].* = .{ cmf, flags + @as(u8, @intCast((31 - base % 31) % 31)) };
    if (dictionary) |dict| std.mem.writeInt(u32, result[2..6], Adler32.hash(dict), .big);
    @memcpy(result[header_len..][0..fixture.body_len], fixture.encoded[0..fixture.body_len]);
    std.mem.writeInt(u32, result[result.len - 4 ..][0..4], Adler32.hash(fixture.payload), .big);
    return result;
}

fn checkIncremental(comptime D: type, wire: []const u8, expected: []const u8, prefix_len: usize, strict: bool) !void {
    inline for (.{ D.ZlibIncrementalDecoder, D.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var history: [65536]u8 = undefined;
        var options: Decoder.Options = .{};
        if (@hasDecl(Decoder, "selectedFormat"))
            options.enforce_zlib_window_distance = strict
        else
            options.enforce_window_distance = strict;
        var decoder = try Decoder.init(options, &history);
        const output = try a.alloc(u8, expected.len + 1);
        defer a.free(output);
        @memset(output, sentinel);
        var read: usize = 0;
        var written: usize = 0;
        for (0..wire.len + expected.len) |_| {
            const result = decoder.step(wire[read..][0..@min(wire.len - read, 9)], output[written..][0..@min(output.len - written, 31)]) catch |err| {
                if (!strict or prefix_len == expected.len) return err;
                try t.expectEqual(error.InvalidMatch, err);
                const snap = decoder.snapshot();
                written += snap.last_step_progress.output_written;
                try t.expectEqual(prefix_len, written);
                try t.expectEqual(@as(Count, prefix_len), snap.total_output);
                try t.expectEqualSlices(u8, expected[0..written], output[0..written]);
                try t.expect(std.mem.allEqual(u8, output[written..], sentinel));
                break;
            };
            read += result.progress.input_read;
            written += result.progress.output_written;
            if (result.status == .done) {
                try t.expectEqual(expected.len, prefix_len);
                try t.expectEqual(expected.len, written);
                try t.expectEqual(wire.len, read);
                try t.expectEqualSlices(u8, expected, output[0..written]);
                try decoder.finish();
                break;
            }
            try t.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
        } else return error.TestUnexpectedResult;
    }
}

fn fixturesAndFacades(comptime D: type) !void {
    const strict: D.ZlibDecodeOptions = .{ .enforce_window_distance = true };
    for ([_]bool{ false, true }) |dynamic| {
        const valid = try fixtures.windowDistance(a, 512, dynamic, 0, "", false);
        defer valid.deinit(a);
        const invalid = try fixtures.windowDistance(a, 513, dynamic, 0, "", false);
        defer invalid.deinit(a);
        const exact = try member(valid, 9, null);
        defer a.free(exact);
        const too_far = try member(invalid, 9, null);
        defer a.free(too_far);
        const larger_window = try member(invalid, 10, null);
        defer a.free(larger_window);
        var output: [2048]u8 = undefined;
        for ([_][]const u8{ exact, larger_window }, [_][]const u8{ valid.payload, invalid.payload }) |input, expected| {
            try t.expectEqual(expected.len, try D.decodeZlibWithOptions(input, &output, strict));
            try t.expectEqualSlices(u8, expected, output[0..expected.len]);
            try checkIncremental(D, input, expected, expected.len, true);
        }
        try t.expectEqual(invalid.payload.len, try D.decodeZlib(too_far, &output));
        @memset(&output, sentinel);
        try t.expectError(error.InvalidMatch, D.decodeZlibWithOptions(too_far, &output, strict));
        try t.expectEqualSlices(u8, invalid.payload[0..513], output[0..513]);
        try t.expect(std.mem.allEqual(u8, output[513..], sentinel));
        try t.expectError(error.InvalidMatch, D.decodeZlibOrGzipPrefixWithOptions(too_far, &output, .{ .zlib = strict }));
        try t.expectError(error.InvalidMatch, D.decodedZlibSizeWithOptions(too_far, &output, strict));
        try t.expectError(error.InvalidMatch, D.decodeZlibAllocWithOptions(a, too_far, strict));
        try t.expectError(error.InvalidMatch, D.decodeZlibAllocWithOptionsExactSize(a, too_far, strict, invalid.payload.len));
        try checkIncremental(D, too_far, invalid.payload, 513, true);
        try checkIncremental(D, too_far, invalid.payload, invalid.payload.len, false);

        const both = try std.mem.concat(a, u8, &.{ exact, larger_window });
        defer a.free(both);
        const expected = try std.mem.concat(a, u8, &.{ valid.payload, invalid.payload });
        defer a.free(expected);
        try t.expectEqual(expected.len, try D.decodeZlibConcatenatedWithOptions(both, &output, strict));
        try t.expectEqualSlices(u8, expected, output[0..expected.len]);
        const observed = D.probeZlibConcatenatedWithOptions(both, &output, strict);
        try t.expect(observed.ok);
        try t.expectEqual(@as(?usize, 2), observed.member_count);
        @memcpy(both[exact.len..][0..2], too_far[0..2]);
        const failed = D.probeZlibConcatenatedWithOptions(both, &output, strict);
        try t.expect(!failed.ok);
        try t.expectEqual(@as(?usize, 1), failed.member_index);
        try t.expectError(error.InvalidMatch, D.decodeZlibConcatenatedWithDictionarySetAndOptions(both, &output, D.ZlibDictionarySet.fromEntries(&.{}), strict));
    }
}

fn largeChunks(comptime D: type) !void {
    // Two Stored blocks put the match beyond the 64 KiB contiguous join tier.
    const fixture = try fixtures.windowDistance(a, 513, true, 66000, "", false);
    defer fixture.deinit(a);
    const small = try member(fixture, 9, null);
    defer a.free(small);
    const large = try member(fixture, 10, null);
    defer a.free(large);
    const strict: D.ZlibDecodeOptions = .{ .enforce_window_distance = true };
    const output = try a.alloc(u8, fixture.payload.len);
    defer a.free(output);
    const chunks: [4][]const u8 = .{ small[0..1], small[1..32769], "", small[32769..] };
    try t.expectError(error.InvalidMatch, D.decodeZlibChunksIntoWithOptions(&chunks, output, strict));
    try t.expectError(error.InvalidMatch, D.decodeZlibChunksAllocWithOptions(a, &chunks, strict));
    try t.expectError(error.InvalidMatch, D.decodeZlibAllocWithOptions(a, small, strict));
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(a);
    try list.appendSlice(a, "old");
    try t.expectError(error.InvalidMatch, D.decodeZlibAppendWithOptions(a, &list, small, strict));
    try t.expectEqualStrings("old", list.items);
    const decoded = try D.decodeZlibAllocWithOptions(a, large, strict);
    defer a.free(decoded);
    try t.expectEqualSlices(u8, fixture.payload, decoded);
}

fn dictionaryAndMembers(comptime D: type) !void {
    const dictionary = "abcde" ** 250;
    const prepared = D.ZlibPreparedDictionary.init(dictionary);
    const entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.preparedEntry(prepared)};
    const set = D.ZlibDictionarySet.fromEntries(&entries);
    const strict: D.ZlibDecodeOptions = .{ .enforce_window_distance = true };
    const fixture = try fixtures.windowDistance(a, 513, true, 0, dictionary, false);
    defer fixture.deinit(a);
    const wider = try member(fixture, 10, dictionary);
    defer a.free(wider);
    const narrow = try member(fixture, 9, dictionary);
    defer a.free(narrow);
    const members = try std.mem.concat(a, u8, &.{ wider, narrow });
    defer a.free(members);
    var output: [2 * 258]u8 = @splat(sentinel);
    try t.expectError(error.NeedDictionary, D.decodeZlibWithOptions(narrow, &output, strict));
    try t.expectError(error.ChecksumMismatch, D.decodeZlibWithDictionaryAndOptions(narrow, &output, "wrong", strict));
    try t.expectError(error.InvalidMatch, D.decodeZlibWithDictionaryAndOptions(narrow, &output, dictionary, strict));
    try t.expectError(error.InvalidMatch, D.decodeZlibConcatenatedWithDictionarySetAndOptions(members, &output, set, strict));
    try t.expectEqualSlices(u8, fixture.payload, output[0..258]);
    try t.expect(std.mem.allEqual(u8, output[258..], sentinel));

    inline for (.{ D.ZlibIncrementalDecoder, D.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var options: Decoder.Options = .{ .allow_concatenated = true };
        if (@hasDecl(Decoder, "selectedFormat"))
            options.enforce_zlib_window_distance = true
        else
            options.enforce_window_distance = true;
        var history: [32768]u8 = undefined;
        var decoder = try Decoder.initWithDictionarySet(options, &history, set);
        @memset(&output, sentinel);
        try t.expectError(error.InvalidMatch, decoder.step(members, &output));
        try t.expectEqual(@as(Count, 258), decoder.snapshot().total_output);
        try t.expectEqual(@as(?Count, wider.len), decoder.memberEndOffset());
        try t.expectEqualSlices(u8, fixture.payload, output[0..258]);
        try t.expect(std.mem.allEqual(u8, output[258..], sentinel));

        decoder = try Decoder.init(options, &history);
        try t.expectError(error.NeedDictionary, decoder.step(narrow, &output));
        try t.expectEqual(@as(?u32, prepared.id), decoder.requiredDictionaryId());
        try decoder.providePreparedDictionary(prepared);
        try t.expectError(error.InvalidMatch, decoder.step(narrow[6..], &output));
        decoder.reset();
        try t.expectError(error.NeedDictionary, decoder.step(wider, &output));
        try decoder.providePreparedDictionary(prepared);
        try t.expectEqual(@as(usize, 258), (try decoder.step(wider[6..], &output)).progress.output_written);
        try decoder.finish();
    }
}

fn semantic(comptime D: type) !void {
    const fixture = try fixtures.windowDistance(a, 8193, true, 0, "", false);
    defer fixture.deinit(a);
    const narrow = try member(fixture, 13, null);
    defer a.free(narrow);
    const wide = try member(fixture, 15, null);
    defer a.free(wide);
    try t.expect(narrow.len > 4096);
    const Decoder = D.ZlibIncrementalDecoder;
    const Raw = D.RawDeflateIncrementalFixedLiteralDecoder;
    var history: [Raw.recommended_history_len]u8 = undefined;
    var workspace: Raw.SemanticWorkspace = undefined;
    const output = try a.alloc(u8, fixture.payload.len);
    defer a.free(output);
    var decoder = try Decoder.init(.{ .enforce_window_distance = true }, &history);
    try decoder.raw.attachSemanticWorkspace(&workspace);
    try t.expectError(error.InvalidMatch, decoder.step(narrow, output));
    try t.expectEqual(@as(Count, 0), decoder.raw.semanticBlocksStarted());
    try t.expectEqual(@as(Count, 8193), decoder.snapshot().total_output);
    decoder.reset();
    try t.expectEqual(.done, (try decoder.step(wide, output)).status);
    try t.expect(decoder.raw.semanticBlocksStarted() != 0);
    try t.expectEqualSlices(u8, fixture.payload, output);
}

fn autoGzip(comptime D: type) !void {
    const fixture = try fixtures.windowDistance(a, 513, false, 0, "", false);
    defer fixture.deinit(a);
    const header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03";
    var footer: [8]u8 = undefined;
    std.mem.writeInt(u32, footer[0..4], checksum.Crc32.hash(fixture.payload), .little);
    std.mem.writeInt(u32, footer[4..8], @intCast(fixture.payload.len), .little);
    const wire = try std.mem.concat(a, u8, &.{ header, fixture.encoded[0..fixture.body_len], &footer });
    defer a.free(wire);
    var history: [32768]u8 = undefined;
    var output: [771]u8 = undefined;
    var decoder = try D.ZlibOrGzipIncrementalDecoder.init(.{
        .max_zlib_window_bits = 8,
        .enforce_zlib_window_distance = true,
    }, &history);
    const streamed = try decoder.step(wire, &output);
    try t.expectEqual(.done, streamed.status);
    try t.expectEqual(wire.len, streamed.progress.input_read);
    try t.expectEqualStrings(fixture.payload, &output);
    const whole = try D.decodeZlibOrGzipPrefixWithOptions(wire, &output, .{
        .zlib = .{ .max_window_bits = 8, .enforce_window_distance = true },
    });
    try t.expectEqual(.gzip, whole.format);
    try t.expectEqualStrings(fixture.payload, &output);
}

fn png(comptime D: type) !void {
    const strict: D.ZlibDecodeOptions = .{ .enforce_window_distance = true };
    const fixture = try fixtures.windowDistance(a, 513, true, 0, "", true);
    defer fixture.deinit(a);
    const narrow = try member(fixture, 9, null);
    defer a.free(narrow);
    const wide = try member(fixture, 10, null);
    defer a.free(wide);
    var history: [65536]u8 = undefined;
    var filtered: [771]u8 = undefined;
    var previous: [771]u8 = undefined;
    var raw_output: [772]u8 = undefined;
    var output: [771]u8 = undefined;
    const info = try D.pngImageInfo(output.len, 1, 8, .grayscale);
    const chunks: [3][]const u8 = .{ narrow[0..1], narrow[1..64], narrow[64..] };
    try t.expectError(error.InvalidMatch, D.decodePngZlibImageWithOptions(narrow, &raw_output, &filtered, &previous, info, strict, &output));
    try t.expectError(error.InvalidMatch, D.decodePngStreamingZlibImageWithOptions(narrow, &history, &filtered, &previous, info, strict, &output));
    try t.expectError(error.InvalidMatch, D.decodePngStreamingZlibImageFromChunksWithOptionsDirect(&chunks, &history, &filtered, &previous, info, strict, &output));
    try t.expectError(error.InvalidMatch, D.decodePngWindowedZlibImageWithOptions(narrow, &history, info, strict, &output));
    try t.expectError(error.InvalidMatch, D.decodePngFilter0DynamicZlibImageWithOptions(narrow, info, strict, &output));
    _ = try D.decodePngFilter0DynamicZlibImageWithOptions(wide, info, strict, &output);
    try t.expectEqualSlices(u8, fixture.payload[1..], &output);
    _ = try D.decodePngWindowedZlibImageWithOptions(wide, &history, info, strict, &output);
    try t.expectEqualSlices(u8, fixture.payload[1..], &output);
    _ = try D.decodePngStreamingZlibImageWithOptions(narrow, &history, &filtered, &previous, info, .{}, &output);
    try t.expectEqualSlices(u8, fixture.payload[1..], &output);
}

pub fn contracts(comptime D: type) !void {
    try fixturesAndFacades(D);
    try largeChunks(D);
    try dictionaryAndMembers(D);
    try semantic(D);
    try autoGzip(D);
    try png(D);
}
