const std = @import("std");
const core = @import("../../core.zig");
const legacy = @import("../legacy/test_support.zig");
const t = std.testing;
const a = t.allocator;
const limit_error = error.OutputLimitExceeded;
const sentinel = 0xa5;

// libzstd 1.6.0, level 3, checksum enabled and content size omitted.
const compressed = "\x28\xb5\x2f\xfd\x04\x08\x9d\x00\x00\x60\x61\x62\x72\x61\x63\x61\x64\x61\x62\x72\x61\x21\x01\x00\xf1\xff\x2f\x49\x60\x33\x89\xd1";
const compressed_plain = ("abracadabra!" ** 171)[0..2048];
const rle = "\x28\xb5\x2f\xfd\x00\x08\x03\x40\x00r";
const rle_plain = "r" ** 2048;
const raw = "\x28\xb5\x2f\xfd\x00\x08\x01\x40\x00" ++ rle_plain;
const small = "\x28\xb5\x2f\xfd\x20\x03\x19\x00\x00pre";
const skip = "\x5f\x2a\x4d\x18\x04\x00\x00\x00skip";

fn frontends(comptime Z: type) !void {
    var output: [2049]u8 = undefined;
    for ([_][]const u8{ raw, rle, compressed }, [_][]const u8{ rle_plain, rle_plain, compressed_plain }) |frame, plain| {
        for ([_]Z.FrameFormat{ .standard, .magicless }) |format| {
            const wire = if (format == .standard) frame else frame[4..];
            const tight: Z.FrameDecodeOptions = .{ .format = format, .max_block_size = 1024 };
            const exact: Z.FrameDecodeOptions = .{ .format = format, .max_block_size = 2048, .expected_output_len = 2048 };
            @memset(&output, sentinel);
            var failing = t.FailingAllocator.init(a, .{ .fail_index = 0, .resize_fail_index = 0 });
            const no_alloc = failing.allocator();
            var list: std.ArrayList(u8) = .empty;
            defer list.deinit(a);
            try list.ensureTotalCapacityPrecise(a, 2051);
            list.appendSliceAssumeCapacity("old");
            @memset(list.unusedCapacitySlice(), sentinel);
            const old = list.items.ptr;
            const capacity = list.capacity;

            try t.expectError(limit_error, Z.decodedFrameSizeWithOptions(wire, tight));
            try t.expectError(limit_error, Z.decodeFrameIntoWithOptions(no_alloc, wire, &output, tight));
            try t.expectError(limit_error, Z.decodeFrameAppendWithOptions(no_alloc, &list, wire, tight));
            try t.expectError(limit_error, Z.decodeFrameAllocWithOptions(no_alloc, wire, tight));
            try t.expectEqual(old, list.items.ptr);
            try t.expectEqual(capacity, list.capacity);
            try t.expect(std.mem.allEqual(u8, &output, sentinel));
            try t.expectEqualStrings("old", list.items);
            try t.expect(std.mem.allEqual(u8, list.unusedCapacitySlice(), sentinel));
            try t.expect(!failing.has_induced_failure);

            try t.expectEqual(@as(core.StreamCount, plain.len), try Z.decodedFrameSizeWithOptions(wire, exact));
            try t.expectEqual(plain.len, try Z.decodeFrameIntoWithOptions(a, wire, &output, exact));
            try t.expectEqualStrings(plain, output[0..plain.len]);
            try t.expectEqual(@as(u8, sentinel), output[plain.len]);
        }
    }
}

fn chunksAndErrors(comptime Z: type) !void {
    var scratch: [small.len + skip.len + raw.len]u8 = undefined;
    var output: [3 + 2048]u8 = undefined;
    for ([_][]const u8{ raw, rle, compressed }, [_]usize{ 1024, 1024, 18 }) |frame, cap| {
        const chunks = [_][]const u8{ small, "", skip, frame[0..1], frame[1..7], "", frame[7..] };
        const tight: Z.FrameDecodeOptions = .{ .max_block_size = cap };
        @memset(&scratch, sentinel);
        @memset(&output, sentinel);
        try t.expectError(limit_error, Z.decodeFrameChunksIntoWithOptions(a, &chunks, &scratch, &output, tight));
        try t.expect(std.mem.allEqual(u8, &scratch, sentinel));
        try t.expect(std.mem.allEqual(u8, &output, sentinel));
        try t.expectEqual(@as(core.StreamCount, output.len), try Z.decodedFrameChunksSizeWithOptions(&chunks, &scratch, .{ .max_block_size = 2048 }));
    }

    // 19 encoded bytes fit; the match makes the regenerated block too big.
    const chunks = [_][]const u8{ small, compressed[0..7], compressed[7..] };
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(limit_error, Z.decodeFrameChunksAllocWithOptions(failing.allocator(), &chunks, &scratch, .{ .max_block_size = 19 }));
    try t.expect(!failing.has_induced_failure);
    const joined = small ++ compressed;
    try t.expectError(limit_error, Z.decodedFrameSizeWithOptions(joined, .{ .max_block_size = 1024 }));
    try t.expectEqual(@as(core.StreamCount, output.len), try Z.decodedFrameSizeWithOptions(joined, .{ .max_block_size = 2048 }));

    try t.expectError(limit_error, Z.decodedFrameSizeWithOptions(compressed[0..9], .{ .max_block_size = 18 }));
    try t.expectError(error.TruncatedFrame, Z.decodedFrameSizeWithOptions(compressed[0..9], .{ .max_block_size = 19 }));
    const bad_window = rle[0..5] ++ "\x00" ++ rle[6..]; // Frame maximum is 1 KiB.
    try t.expectError(error.CorruptFrame, Z.decodedFrameSizeWithOptions(bad_window, .{ .max_block_size = 1 }));
    for ([_]usize{ 0, 128 * 1024 + 1 }) |invalid| {
        try t.expectError(error.InvalidBlockPlan, Z.decodedFrameSizeWithOptions("", .{ .max_block_size = invalid }));
        try t.expectError(error.InvalidBlockPlan, Z.decodeFrameChunksAllocWithOptions(failing.allocator(), &.{}, &scratch, .{ .max_block_size = invalid }));
    }
}

fn reusable(comptime Z: type) !void {
    const tight: Z.FrameDecodeOptions = .{ .max_block_size = 1024 };
    var decoder = Z.NativeFrameDecoder.initWithOptions(a, tight);
    defer decoder.deinit();
    const warm = try decoder.decodeScratch(small);
    try t.expectEqualStrings("pre", warm);
    var output: [2048]u8 = @splat(sentinel);
    try t.expectError(limit_error, decoder.decodeIntoSlice(compressed, &output));
    try t.expectError(limit_error, decoder.decodeAlloc(rle));
    try t.expectError(limit_error, decoder.decodeScratch(raw));
    try t.expectError(limit_error, decoder.decodedSize(compressed));
    try t.expectEqualStrings("pre", warm);
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    const exact = try decoder.decodeIntoSliceWithOptions(compressed, &output, .{ .max_block_size = 2048 });
    try t.expectEqual(@as(usize, 2048), exact);
    try t.expectEqualStrings(compressed_plain, &output);
    try t.expectError(limit_error, decoder.decodeIntoSlice(compressed, &output));

    const with_id = compressed[0..4] ++ "\x05\x08\x07" ++ compressed[6..];
    const dictionaries = [_]Z.NativeDictionary{Z.NativeDictionary.init(7, "history")};
    const catalog = Z.NativeDictionarySet.init(&dictionaries);
    try t.expectError(error.NeedDictionary, Z.decodedFrameSizeWithOptions(with_id, tight));
    try t.expectError(limit_error, Z.decodedFrameSizeWithOptions(with_id, .{
        .max_block_size = 1024,
        .dictionary_set = catalog,
    }));
    try t.expectEqual(@as(usize, 2048), try decoder.decodeIntoSliceWithOptions(with_id, &output, .{
        .max_block_size = 2048,
        .dictionary_set = catalog,
    }));
    try t.expectEqualStrings(compressed_plain, &output);
}

fn legacyFrames(comptime Z: type) !void {
    inline for (.{ "legacy-v01-raw-block", "legacy-v07-single-stream-checksum" }, .{ 2, 100 }, .{ 0x2c1bc603fe31338c, 0xde13bd17aca1efa4 }) |name, expected, hash| {
        const wire = try legacy.decodeHex(name ++ ".frame.hex");
        defer a.free(wire);
        var output: [expected]u8 = @splat(sentinel);
        const limit: Z.FrameDecodeOptions = .{ .max_block_size = expected - 1 };
        var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
        try t.expectError(limit_error, Z.decodedFrameSizeWithOptions(wire, limit));
        try t.expectError(limit_error, Z.decodeFrameIntoWithOptions(failing.allocator(), wire, &output, limit));
        try t.expect(std.mem.allEqual(u8, &output, sentinel));
        try t.expect(!failing.has_induced_failure);
        try t.expectEqual(@as(usize, expected), try Z.decodeFrameIntoWithOptions(a, wire, &output, .{ .max_block_size = expected }));
        try t.expectEqual(@as(u64, hash), std.hash.XxHash64.hash(0, &output));
    }
}

fn seekable(comptime Z: type) !void {
    const entries = [_]Z.NativeSeekTableFrameSize{
        .{ .compressed_size = small.len, .decompressed_size = 3 },
        .{ .compressed_size = compressed.len, .decompressed_size = 2048 },
        .{ .compressed_size = rle.len, .decompressed_size = 2048 },
    };
    var wire: [160]u8 = undefined;
    const members = small ++ compressed ++ rle;
    @memcpy(wire[0..members.len], members);
    const table_len = try Z.encodeNativeSeekTableInto(&entries, false, wire[members.len..]);
    const stream = wire[0 .. members.len + table_len];
    const table = try Z.inspectNativeSeekTable(stream);
    var index_storage: [entries.len]Z.NativeSeekTableEntry = undefined;
    const index = try Z.buildNativeSeekIndex(table, &index_storage);
    const tight: Z.NativeSeekableRangeDecodeOptions = .{ .max_block_size = 1024 };
    const exact: Z.NativeSeekableRangeDecodeOptions = .{ .max_block_size = 2048 };
    var scratch: [2048]u8 = @splat(sentinel);
    var output: [2]u8 = @splat(sentinel);

    try t.expectError(limit_error, Z.decodeNativeSeekableRangeIntoWithOptions(stream, 2, &output, &scratch, tight));
    // The first entry was verified, but the second was never staged.
    try t.expectEqualSlices(u8, &.{ 'e', sentinel }, &output);
    try t.expectEqualStrings("pre", scratch[0..3]);
    try t.expect(std.mem.allEqual(u8, scratch[3..], sentinel));
    try t.expectEqual(@as(usize, 2), try Z.decodeNativeSeekableRangeIntoWithIndexAndOptions(index, 2, &output, &scratch, exact));
    try t.expectEqualStrings("ea", &output);

    // A known oversize RLE block is rejected before allocating or publishing.
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
    try t.expectError(limit_error, Z.decodeNativeSeekableRangeAllocWithOptions(failing.allocator(), stream, 3 + 2048, 1, tight));
    try t.expect(!failing.has_induced_failure);
    @memset(&output, sentinel);
    @memset(&scratch, sentinel);
    try t.expectError(limit_error, Z.decodeNativeSeekableRangeIntoWithIndexAndOptions(index, 3 + 2048 - 1, &output, &scratch, tight));
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    try t.expect(std.mem.allEqual(u8, &scratch, sentinel));
    const first = try Z.decodeNativeSeekableRangeAllocWithIndexAndOptions(a, index, 0, 3, .{ .max_block_size = 3 });
    defer a.free(first);
    try t.expectEqualStrings("pre", first);
}

pub fn contracts(comptime Z: type) !void {
    try frontends(Z);
    try chunksAndErrors(Z);
    try reusable(Z);
    try legacyFrames(Z);
    try seekable(Z);
}
