//! Independent scalar emission checks for compact tables and batched zero runs.
const std = @import("std");
pub fn checkPairs(comptime pairs: anytype, comptime lengths: anytype, comptime codes: anytype) !void {
    for (pairs, 0..) |pair, index| {
        const first: u8 = @truncate(index);
        const second: u8 = @truncate(index >> 8);
        const count: u6 = @as(u6, lengths[first]) + lengths[second];
        const bits = @as(u32, codes[first]) | (@as(u32, codes[second]) << lengths[first]);
        try std.testing.expectEqual(count, @as(u6, @intCast(pair >> 24)));
        try std.testing.expectEqual(bits, pair & 0x00ff_ffff);
    }
}
pub fn checkZeroRuns(comptime Writer: type, comptime optimized: anytype, comptime lengths: anytype, comptime codes: anytype, comptime lengthCode: anytype) !void {
    const allocator = std.testing.allocator;
    for ([_]u3{ 0, 1, 5, 7 }) |prefix| {
        for (1..4097) |run| {
            var expected: Writer = .{};
            defer expected.deinit(allocator);
            var actual: Writer = .{};
            defer actual.deinit(allocator);
            expected.scratch = if (prefix == 0) 0 else 1;
            actual.scratch = expected.scratch;
            expected.bit_index = prefix;
            actual.bit_index = prefix;
            try expected.writeBits(allocator, codes[0], lengths[0]);
            var remaining = run - 1;
            while (remaining >= 258) : (remaining -= 258)
                try expected.writeBits(allocator, codes[285], lengths[285] + 1);
            if (remaining > 4) {
                const length = lengthCode(remaining);
                try expected.writeBits(allocator, codes[length.symbol], lengths[length.symbol]);
                try expected.writeBits(allocator, length.extra, length.extra_bits + 1);
            } else for (0..remaining) |_| try expected.writeBits(allocator, codes[0], lengths[0]);
            try optimized(allocator, &actual, run);
            try expected.alignToByte(allocator);
            try actual.alignToByte(allocator);
            try std.testing.expectEqualSlices(u8, expected.bytes.items, actual.bytes.items);
        }
    }
}
