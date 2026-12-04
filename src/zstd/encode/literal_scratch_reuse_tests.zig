//! The level encoder retains the small-Huffman literal section buffers.
const std = @import("std");

fn fill(input: []u8, seed: u32) void {
    var state: u32 = seed;
    for (input, 0..) |*byte, i| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = if (i >= 6000 and i % 5 == 0) input[i - 6000] else @truncate((state >> 24) % 180 + 20);
    }
}

pub fn contracts(comptime C: type) !void {
    const a = std.testing.allocator;
    const first = try a.alloc(u8, 256 * 1024);
    defer a.free(first);
    const second = try a.alloc(u8, 256 * 1024);
    defer a.free(second);
    fill(first, 0x243f_6a88);
    fill(second, 0x9e37_79b9);
    for ([_]c_int{ 1, 3, 7, 19 }) |level| {
        var encoder = C.LevelFrameEncoder.init(a);
        defer encoder.deinit();
        _ = try encoder.encodeScratch(second, level);
        const retained = try encoder.primary.retainedRequestedBytes();
        // A warmed call keeps the wire of a fresh encoder and leaves the
        // retained capacity unchanged for an input of the same size.
        const warmed_wire = try encoder.encodeScratch(second, level);
        try std.testing.expectEqual(retained, try encoder.primary.retainedRequestedBytes());
        var fresh = C.LevelFrameEncoder.init(a);
        defer fresh.deinit();
        try std.testing.expectEqualSlices(u8, try fresh.encodeScratch(second, level), warmed_wire);
        const decoded = try C.decodeFrameAlloc(a, warmed_wire);
        defer a.free(decoded);
        try std.testing.expectEqualSlices(u8, second, decoded);
        // A different input through the warmed encoder keeps its own wire.
        const other_wire = try encoder.encodeScratch(first, level);
        try std.testing.expectEqualSlices(u8, try fresh.encodeScratch(first, level), other_wire);
        const other_decoded = try C.decodeFrameAlloc(a, other_wire);
        defer a.free(other_decoded);
        try std.testing.expectEqualSlices(u8, first, other_decoded);
    }
}

pub fn ladderContracts(comptime C: type) !void {
    const a = std.testing.allocator;
    // A multi-block frame above the Zstd block maximum exercises the larger
    // adaptive probe and the deferred smallest candidate; a single-block
    // frame exercises the plain ladder.
    const large = try a.alloc(u8, 300 * 1024);
    defer a.free(large);
    const small = try a.alloc(u8, 40 * 1024);
    defer a.free(small);
    fill(large, 0x51ed_270b);
    fill(small, 0x9e37_79b9);
    for ([_]c_int{ 4, 7, 12, 19 }) |level| {
        for ([_][]const u8{ large, small }) |input| {
            const one_shot = try C.encodeFrameWithLevelAndOptionsAlloc(a, input, level, .{});
            defer a.free(one_shot);
            var encoder = C.LevelFrameEncoder.init(a);
            defer encoder.deinit();
            _ = try encoder.encodeScratch(input, level);
            const retained = try encoder.retainedRequestedBytes();
            try std.testing.expectEqualSlices(u8, one_shot, try encoder.encodeScratch(input, level));
            try std.testing.expectEqual(retained, try encoder.retainedRequestedBytes());
        }
    }
}
