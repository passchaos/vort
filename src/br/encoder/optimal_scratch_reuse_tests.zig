const std = @import("std");
const br = @import("../../br.zig");

fn fill(input: []u8, seed: u32) void {
    var state: u32 = seed;
    for (input, 0..) |*byte, i| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = if (i >= 6000 and i % 5 == 0) input[i - 6000] else @truncate((state >> 24) % 180 + 20);
    }
}

test "Brotli planned stream encoder retains the optimal parser scratch across calls" {
    const a = std.testing.allocator;
    const first = try a.alloc(u8, 256 * 1024);
    defer a.free(first);
    const second = try a.alloc(u8, 256 * 1024);
    defer a.free(second);
    fill(first, 0x243f_6a88);
    fill(second, 0x9e37_79b9);
    for ([_]u4{ 5, 8, 11 }) |quality| {
        const options = br.PlannedStreamChunksOptions{ .quality = quality };
        var encoder = br.PlannedStreamEncoder.init(a);
        defer encoder.deinit();
        const first_wire = try a.dupe(u8, try encoder.encodeChunksScratchWithOptions(&.{first}, options));
        defer a.free(first_wire);
        // The optimal parser ran and left its tables and tokens retained.
        const retained = encoder.stream_state.optimal_scratch.retainedCapacity();
        try std.testing.expect(retained > 0);
        const second_wire = try encoder.encodeChunksScratchWithOptions(&.{second}, options);
        // A warmed call keeps the wire of a fresh encoder and does not grow
        // the retained scratch for an input of the same size.
        var fresh = br.PlannedStreamEncoder.init(a);
        defer fresh.deinit();
        try std.testing.expectEqualSlices(u8, try fresh.encodeChunksScratchWithOptions(&.{second}, options), second_wire);
        try std.testing.expectEqual(retained, encoder.stream_state.optimal_scratch.retainedCapacity());
        const decoded = try br.decodeStreamAlloc(a, second_wire);
        defer a.free(decoded);
        try std.testing.expectEqualSlices(u8, second, decoded);
    }
}
