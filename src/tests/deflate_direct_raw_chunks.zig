//! Exercise the package exports without a compressed join scratch argument.
const std = @import("std");
const t = std.testing;

pub fn contracts(comptime Root: type) !void {
    const into: *const fn ([]const []const u8, []u8) Root.DeflateError!Root.DeflateDecodeResult = Root.decodeRawDeflateChunksInto;
    const with_dictionary: *const fn ([]const []const u8, []u8, []const u8) Root.DeflateError!Root.DeflateDecodeResult = Root.decodeRawDeflateChunksIntoWithDictionary;
    try t.expect(into == &Root.deflate.decodeRawChunksInto);
    try t.expect(with_dictionary == &Root.deflate.decodeRawChunksIntoWithDictionary);

    const wire = [_]u8{ 0x4b, 0x4c, 0x4a, 0x4e, 0x49, 0x4d, 3, 0, 'x', 'y', 'z' };
    const chunks = [_][]const u8{ "", wire[0..1], wire[1..3], "", wire[3..9], wire[9..], "" };
    var storage: [22]u8 = @splat(0xa5);
    var oracle: [22]u8 = @splat(0xa5);
    const expected = try Root.decodeRawDeflate(&wire, oracle[8..14]);
    try t.expectEqual(@as(usize, 8), expected.input_read);
    try t.expectEqual(@as(usize, 6), expected.output_written);
    for (0..2) |_| {
        const result = try into(&chunks, storage[8..14]);
        try t.expectEqualDeep(expected, result);
        try t.expectEqualSlices(u8, &oracle, &storage);
    }
    const empty_dictionary = try with_dictionary(&chunks, storage[8..14], "");
    try t.expectEqualDeep(expected, empty_dictionary);
    var join: [wire.len]u8 = undefined;
    const joined = try Root.decodeRawDeflateChunks(&chunks, &join, storage[8..14]);
    try t.expectEqualDeep(expected, joined);
    try t.expectEqualSlices(u8, &oracle, &storage);

    const dict_wire = [_]u8{ 0x8b, 0x48, 0x44, 0x13, 0, 0 };
    const dict_chunks = [_][]const u8{ dict_wire[0..1], "", dict_wire[1..4], dict_wire[4..] };
    var dict_storage: [33]u8 = @splat(0xa5);
    var dict_oracle: [33]u8 = @splat(0xa5);
    const dict_expected = try Root.decodeRawDeflateWithDictionary(&dict_wire, "abcdefghijklmnop", dict_oracle[8..25]);
    for (0..2) |_| {
        const result = try with_dictionary(&dict_chunks, dict_storage[8..25], "abcdefghijklmnop");
        try t.expectEqualDeep(dict_expected, result);
        try t.expectEqualSlices(u8, "Xabcdefghijklmnop", dict_storage[8..25]);
        try t.expectEqualSlices(u8, &dict_oracle, &dict_storage);
    }
    const dict_before = dict_storage;
    try t.expectError(error.OutputTooSmall, with_dictionary(&dict_chunks, dict_storage[8..24], "abcdefghijklmnop"));
    try t.expect(std.mem.allEqual(u8, dict_storage[0..8], 0xa5));
    try t.expectEqualSlices(u8, dict_before[24..], dict_storage[24..]);

    // Exported admission rejects descriptor, input (including suffix), and dictionary aliases.
    inline for (0..3) |site| {
        var backing: [96]u8 = @splat(0xa5);
        @memcpy(backing[16..27], &wire);
        @memcpy(backing[64..80], "abcdefghijklmnop");
        var borrowed = [_][]const u8{ backing[16..19], "", backing[19..27] };
        const output = switch (site) {
            0 => std.mem.asBytes(&borrowed)[@sizeOf([]const u8)..][0..6],
            1 => backing[24..30],
            2 => backing[59..65],
            else => unreachable,
        };
        const before = backing;
        const descriptors = borrowed;
        try t.expectError(error.InvalidBlockPlan, with_dictionary(&borrowed, output, backing[64..80]));
        try t.expectEqualSlices(u8, &before, &backing);
        for (descriptors, borrowed) |old, current| {
            try t.expectEqual(old.ptr, current.ptr);
            try t.expectEqual(old.len, current.len);
        }
        var retry: [6]u8 = undefined;
        const result = try into(&borrowed, &retry);
        try t.expectEqualDeep(expected, result);
        try t.expectEqualSlices(u8, "abcdef", &retry);
    }
}
