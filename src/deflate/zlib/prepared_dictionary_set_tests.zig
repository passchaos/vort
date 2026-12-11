const std = @import("std");
const t = std.testing;
const core = @import("../../core.zig");
const deflate = @import("../../deflate.zig");
const Prepared = deflate.ZlibPreparedDictionary;
const Set = deflate.ZlibDictionarySet;
const window = Prepared.window_len;
const plain_len = 60;

// Python zlib 1.2.11, compressobj(level=9, wbits=9 or 15, zdict=d).
// The input for each member is d[-43:] + d[-201:-184]. Both compressed
// payloads require preset history as soon as they start decoding.
const first_wire = "\x18\xf2\xcf\x98\xdb\xd0\x23\x41\x29\x86\x9f\x01\x7d\x8c\x1d\x82";
const second_wire = "\x78\xf9\x09\x2b\x2e\xf3\x23\x41\x29\x86\x9f\x01\x7c\x3e\x1d\x1a";
const rotation = first_wire ++ second_wire ++ first_wire;
const first_id = 0xcf98dbd0;
const second_id = 0x092b2ef3;

fn fillDictionary(bytes: []u8, key: usize) [plain_len]u8 {
    for (bytes, 0..) |*byte, i|
        byte.* = @truncate((17 + 12 * key) * i + i / (257 - 18 * key) + key * 31);
    var plain: [plain_len]u8 = undefined;
    @memcpy(plain[0..43], bytes[bytes.len - 43 ..]);
    @memcpy(plain[43..], bytes[bytes.len - 201 ..][0..17]);
    return plain;
}

fn drain(decoder: anytype, wire: []const u8, output: []u8, input_chunk: usize, output_chunk: usize) !void {
    var read: usize = 0;
    var written: usize = 0;
    while (read < wire.len or written < output.len) {
        const result = try decoder.step(
            wire[read..][0..@min(input_chunk, wire.len - read)],
            output[written..][0..@min(output_chunk, output.len - written)],
        );
        read += result.progress.input_read;
        written += result.progress.output_written;
        try t.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    try decoder.finish();
}

test "zlib incremental prepared dictionary set rotates full IDs using only retained suffixes" {
    var first: [2 * window + 173]u8 = undefined;
    var second: [2 * window + 346]u8 = undefined;
    const first_plain = fillDictionary(&first, 1);
    const second_plain = fillDictionary(&second, 2);
    const expected = first_plain ++ second_plain ++ first_plain;
    const a = Prepared.init(&first);
    var builder: Prepared.Builder = .{};
    try builder.update(second[0..20011]);
    try builder.update(second[20011..61001]);
    try builder.update(second[61001..]);
    const b = builder.finish();
    try t.expectEqual(@as(u32, first_id), a.id);
    try t.expectEqual(@as(u32, second_id), b.id);
    try t.expect(a.id != Prepared.init(a.history).id);
    try t.expect(b.id != Prepared.init(b.history).id);

    var entries = [_]deflate.ZlibDictionaryEntry{ Set.preparedEntry(a), Set.preparedEntry(b) };
    const set = Set.fromEntries(&entries);
    @memset(first[0 .. first.len - window], 0);
    @memset(&second, 0);
    const output = first[0..expected.len];
    const table = std.mem.sliceAsBytes(entries[0..]);
    try t.expectError(error.InvalidBlockPlan, deflate.decodeZlibConcatenatedWithDictionarySet(rotation, table[0..1], set));
    try t.expectError(error.InvalidBlockPlan, deflate.decodeZlibConcatenatedWithDictionarySet(rotation, builder.ring[0..1], set));
    try t.expectEqual(expected.len, try deflate.decodeZlibConcatenatedWithDictionarySet(rotation, output, set));
    try t.expectEqualSlices(u8, &expected, output);
    const allocated = try deflate.decodeZlibConcatenatedAllocWithDictionarySetExactSize(t.allocator, rotation, set, expected.len);
    defer t.allocator.free(allocated);
    try t.expectEqualSlices(u8, &expected, allocated);

    inline for (.{ deflate.ZlibIncrementalDecoder, deflate.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var history: [window]u8 = undefined;
        var decoder = try Decoder.initWithDictionarySet(.{ .allow_concatenated = true, .expected_output_len = expected.len }, &history, set);
        const start = try decoder.step(rotation[0..4], &.{});
        try t.expectEqual(4, start.progress.input_read);
        try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
        const before = decoder.snapshot();
        try t.expectError(error.InvalidBlockPlan, decoder.step(rotation[4..], table[0..1]));
        try t.expectError(error.InvalidBlockPlan, decoder.step(rotation[4..], builder.ring[0..1]));
        try t.expectEqualDeep(before, decoder.snapshot());

        var clone: Decoder = undefined;
        try t.expectError(error.OverlappingCloneStorage, decoder.cloneInto(&clone, .{ .history = &builder.ring }));
        var clone_history: [window]u8 = undefined;
        try decoder.cloneInto(&clone, .{ .history = &clone_history });
        try drain(&decoder, rotation[4..], output, 1, 7);
        try t.expectEqualSlices(u8, &expected, output);
        @memset(output, 0);
        try drain(&clone, rotation[4..], output, rotation.len, expected.len);
        try t.expectEqualSlices(u8, &expected, output);
        try t.expectEqual(@as(?core.StreamCount, rotation.len), clone.memberEndOffset());
        clone.reset();
        @memset(output, 0);
        try drain(&clone, rotation, output, 5, 19);
        try t.expectEqualSlices(u8, &expected, output);
    }
}

test "zlib incremental prepared dictionary set misses can be supplied for the current member" {
    var first: [2 * window + 173]u8 = undefined;
    var second: [2 * window + 346]u8 = undefined;
    const first_plain = fillDictionary(&first, 1);
    const second_plain = fillDictionary(&second, 2);
    const a = Prepared.init(&first);
    const b = Prepared.init(&second);
    // Duplicate IDs retain first-match ordering. The second full entry
    // would fail incremental admission if chosen.
    const entries = [_]deflate.ZlibDictionaryEntry{
        Set.preparedEntry(a),
        .{ .id = a.id, .bytes = "incorrect full dictionary" },
        Set.entry(&second),
    };
    const partial = Set.fromEntries(entries[0..2]);
    const mixed = Set.fromEntries(&entries);
    inline for (.{ deflate.ZlibIncrementalDecoder, deflate.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var history: [window]u8 = undefined;
        const options: Decoder.Options = .{ .allow_concatenated = true };
        var decoder = try Decoder.initWithDictionarySet(options, &history, partial);
        var output: [3 * plain_len]u8 = undefined;
        try t.expectError(error.NeedDictionary, decoder.step(rotation, &output));
        const pause = decoder.snapshot().last_step_progress;
        try t.expectEqual(first_wire.len + 6, pause.input_read);
        try t.expectEqual(plain_len, pause.output_written);
        try t.expectEqualSlices(u8, &first_plain, output[0..plain_len]);
        try t.expectEqual(@as(?u32, second_id), decoder.requiredDictionaryId());
        try t.expectError(error.NeedDictionary, decoder.finish());
        try t.expectError(error.DictionaryMismatch, decoder.providePreparedDictionary(a));
        try decoder.providePreparedDictionary(b);
        try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
        try drain(&decoder, rotation[pause.input_read..], output[plain_len .. 3 * plain_len], 3, 9);
        try t.expectEqualSlices(u8, &(second_plain ++ first_plain), output[plain_len .. 3 * plain_len]);
        decoder.reset();
        try t.expectError(error.NeedDictionary, decoder.step(second_wire, &output));
        try t.expectEqual(@as(?u32, second_id), decoder.requiredDictionaryId());

        decoder = try Decoder.initWithDictionarySet(options, &history, mixed);
        try drain(&decoder, rotation, &output, rotation.len, output.len);
        try t.expectEqualSlices(u8, &(first_plain ++ second_plain ++ first_plain), &output);
    }
}

test "zlib incremental prepared dictionary set is borrowed while the autodetector reads gzip" {
    // Python zlib 1.2.11, gzip with a sync flush between ABCD and efgh.
    const gzip = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x04\x03\x72\x74\x72\x76\x01\x00\x00\x00\xff\xff\x4b\x4d\x4b\xcf\x00\x00\xa8\x5b\x49\x5e\x08\x00\x00\x00";
    var first: [2 * window + 173]u8 = undefined;
    const plain = fillDictionary(&first, 1);
    var entries = [_]deflate.ZlibDictionaryEntry{ Set.preparedEntry(Prepared.init(&first)), Set.entry("full dictionary") };
    var history: [window]u8 = undefined;
    var decoder = try deflate.ZlibOrGzipIncrementalDecoder.initWithDictionarySet(.{}, &history, Set.fromEntries(&entries));
    const output = first[0..plain_len];
    try t.expect((try decoder.stepToBlockBoundary(gzip, output)).block_boundary);
    const before = decoder.snapshot();
    try t.expectError(error.InvalidBlockPlan, decoder.captureBlockRestart(first[first.len - 4 ..]));
    try t.expectError(error.InvalidBlockPlan, decoder.captureBlockRestart(std.mem.sliceAsBytes(entries[0..])));
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqualStrings("ABCD", (try decoder.captureBlockRestart(output)).history);
    decoder.reset();
    try drain(&decoder, first_wire, output, 1, 7);
    try t.expectEqualSlices(u8, &plain, output);
}
