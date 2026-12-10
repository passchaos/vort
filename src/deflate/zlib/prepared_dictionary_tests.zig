const std = @import("std");
const t = std.testing;
const deflate = @import("../../deflate.zig");
const Prepared = deflate.ZlibPreparedDictionary;
const window = Prepared.window_len;
const dict_len = 2 * window + 173;

// Python zlib 1.2.11, compressobj(level=9, wbits=15, zdict=d), where d is
// fillDictionary() and the plaintext is d[-43:] + d[-201:-184].
const wire = "\x78\xf9\x65\xc1\xdd\x43\x23\x41\x29\x86\x9f\x01\x94\x7b\x1d\x4d";
const id = 0x65c1dd43;
const plain_len = 60;

fn fillDictionary(bytes: []u8) void {
    for (bytes, 0..) |*byte, i| byte.* = @truncate(17 * i + i / 257);
}

fn expectPlain(output: []const u8, dictionary: []const u8) !void {
    try t.expectEqual(plain_len, output.len);
    try t.expectEqualSlices(u8, dictionary[dictionary.len - 43 ..], output[0..43]);
    try t.expectEqualSlices(u8, dictionary[dictionary.len - 201 ..][0..17], output[43..]);
}

test "zlib incremental prepared dictionary retains the ordered suffix across ring wraps" {
    var bytes: [dict_len]u8 = undefined;
    fillDictionary(&bytes);
    for ([_]usize{ 0, 1, window - 1, window, window + 1, dict_len }) |len| {
        const reference = Prepared.init(bytes[0..len]);
        try t.expectEqualSlices(u8, bytes[len -| window..len], reference.history);
        for ([_]usize{ 1, 997, window, window + 7, dict_len }) |chunk_size| {
            var builder: Prepared.Builder = .{};
            var offset: usize = 0;
            while (offset < len) {
                const end = @min(offset + chunk_size, len);
                try builder.update(bytes[offset..end]);
                try builder.update("");
                offset = end;
            }
            const actual = builder.finish();
            try t.expectEqual(reference.id, actual.id);
            try t.expectEqualSlices(u8, reference.history, actual.history);
            try t.expectEqual(actual.id, builder.finish().id);
        }
    }
    var builder: Prepared.Builder = .{};
    try builder.update(bytes[0 .. window + 11]);
    try builder.update(bytes[window + 11 .. window + 70]);
    const before = builder.finish();
    try t.expectError(error.InvalidBlockPlan, builder.update(before.history[0..1]));
    try t.expectEqual(before.id, builder.finish().id);
    try builder.update(bytes[window + 70 ..]);
    const full = builder.finish();
    try t.expectEqual(@as(u32, id), full.id);
    try t.expectEqualSlices(u8, bytes[dict_len - window ..], full.history);
}

test "zlib incremental prepared dictionary decodes reference members after releasing the prefix" {
    inline for (.{ deflate.ZlibIncrementalDecoder, deflate.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var bytes: [dict_len]u8 = undefined;
        fillDictionary(&bytes);
        const prepared = Prepared.init(&bytes);
        var history: [window]u8 = undefined;
        var decoder = try Decoder.initWithPreparedDictionary(.{ .allow_concatenated = true }, &history, prepared);
        @memset(bytes[0 .. dict_len - window], 0);
        var clone: Decoder = undefined;
        var clone_history: [window]u8 = undefined;
        const early = try decoder.step(wire[0..4], &.{});
        try t.expectEqual(4, early.progress.input_read);
        try decoder.cloneInto(&clone, .{ .history = &clone_history });
        for ([_]*Decoder{ &decoder, &clone }) |d| {
            // Reclaim the discarded prefix for output; the retained suffix is
            // protected even before the pending DICTID has been consumed.
            const output = bytes[0 .. plain_len * 2];
            try t.expectError(error.InvalidBlockPlan, d.step(wire[4..], bytes[dict_len - window ..][0..1]));
            const pair = wire[4..] ++ wire;
            const both = try d.step(pair, output);
            try t.expectEqual(pair.len, both.progress.input_read);
            try t.expectEqual(output.len, both.progress.output_written);
            try d.finish();
            try expectPlain(output[0..plain_len], &bytes);
            try expectPlain(output[plain_len..], &bytes);
            d.reset();
            const again = try d.step(wire, output);
            try t.expectEqual(plain_len, again.progress.output_written);
            try d.finish();
            try expectPlain(output[0..plain_len], &bytes);
        }
    }
}

test "zlib incremental prepared dictionary request retries and releases temporary history" {
    inline for (.{ deflate.ZlibIncrementalDecoder, deflate.ZlibOrGzipIncrementalDecoder }) |Decoder| {
        var bytes: [dict_len]u8 = undefined;
        fillDictionary(&bytes);
        var builder: Prepared.Builder = .{};
        try builder.update(bytes[0..30000]);
        try builder.update(bytes[30000..60000]);
        try builder.update(bytes[60000..]);
        const prepared = builder.finish();
        const wrong = Prepared.init(prepared.history);
        try t.expect(wrong.id != prepared.id);
        var history: [window]u8 = undefined;
        var decoder = try Decoder.initWithPreparedDictionary(.{}, &history, wrong);
        try t.expectError(error.InvalidStreamState, decoder.providePreparedDictionary(prepared));
        try t.expectError(error.NeedDictionary, decoder.step(wire, &.{}));
        try t.expectEqual(@as(?u32, id), decoder.requiredDictionaryId());
        try t.expectError(error.DictionaryMismatch, decoder.providePreparedDictionary(wrong));
        try t.expectEqual(@as(?u32, id), decoder.requiredDictionaryId());
        // Use an independent buffer for the temporary override.
        try decoder.providePreparedDictionary(Prepared.init(&bytes));
        @memset(bytes[dict_len - 201 ..], 0);
        var output: [plain_len]u8 = undefined;
        const result = try decoder.step(wire[6..], &output);
        try t.expectEqual(.done, result.status);
        try t.expectEqual(plain_len, result.progress.output_written);
        try expectPlain(&output, prepared.history);
        decoder.reset();
        try t.expectError(error.NeedDictionary, decoder.step(wire, &.{}));
    }
}

test "zlib incremental prepared dictionary survives gzip restart capture and detection reset" {
    // Python zlib 1.2.11, gzip with a sync flush between ABCD and efgh.
    const gzip = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x04\x03\x72\x74\x72\x76\x01\x00\x00\x00\xff\xff\x4b\x4d\x4b\xcf\x00\x00\xa8\x5b\x49\x5e\x08\x00\x00\x00";
    var bytes: [dict_len]u8 = undefined;
    fillDictionary(&bytes);
    var history: [window]u8 = undefined;
    var decoder = try deflate.ZlibOrGzipIncrementalDecoder.initWithPreparedDictionary(.{}, &history, Prepared.init(&bytes));
    var output: [plain_len]u8 = undefined;
    try t.expect((try decoder.stepToBlockBoundary(gzip, &output)).block_boundary);
    try t.expectError(error.InvalidBlockPlan, decoder.captureBlockRestart(bytes[dict_len - 4 ..]));
    try t.expectEqualStrings("ABCD", (try decoder.captureBlockRestart(bytes[0..4])).history);
    decoder.reset();
    try t.expectEqual(.done, (try decoder.step(wire, &output)).status);
    try expectPlain(&output, &bytes);
}
