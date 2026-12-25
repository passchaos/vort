const std = @import("std");
const testing = std.testing;

pub fn contracts(comptime append: anytype, comptime copy: anytype) !void {
    var bytes: [173]u8 = undefined;
    for (&bytes, 0..) |*v, index| v.* = @truncate(37 * index + 11);
    const chunks = [_]usize{ 1, 3, 0, 8, 2, 17, 5, 4 };
    var wrapped: usize = 0;
    for (0..22) |limit| {
        var storage = [_]u8{0xdb} ** 24;
        var history = std.ArrayList(u8).initBuffer(storage[0..limit]);
        var oldest: usize = 0;
        var end: usize = 0;
        var step: usize = 0;
        while (end < bytes.len) : (step += 1) {
            const n = @min(chunks[step % chunks.len], bytes.len - end);
            try append(&history, &oldest, limit, bytes[end..][0..n]);
            end += n;
            const retained = @min(limit, end);
            try testing.expectEqual(retained, history.items.len);
            for (bytes[end - retained .. end], 0..) |v, i|
                try testing.expectEqual(v, history.items[(oldest + i) % retained]);
            for (storage[limit..]) |guard| try testing.expectEqual(0xdb, guard);
            if (oldest == 0) continue;
            wrapped += 1;
            for ([_]usize{ 0, 3, 7 }) |current| {
                const start = 2;
                for (1..retained + current + 1) |distance| {
                    var actual = [_]u8{0x5f} ** 48;
                    @memcpy(actual[start..][0..current], bytes[0..current]);
                    var expected = actual;
                    var out = start + current;
                    const length = 31;
                    for (0..length) |j| {
                        const pos = current + j;
                        expected[out + j] = if (distance > pos)
                            bytes[end - (distance - pos)]
                        else
                            expected[start + pos - distance];
                    }
                    try copy(history.items, oldest, &actual, &out, start, distance, length);
                    try testing.expectEqual(start + current + length, out);
                    try testing.expectEqualSlices(u8, &expected, &actual);
                }
            }
            var guard = [_]u8{0xc7} ** 3;
            var cursor: usize = 0;
            try testing.expectError(error.CorruptFrame, copy(history.items, oldest, &guard, &cursor, 1, 0, 4));
            try testing.expectError(error.InvalidMatch, copy(history.items, oldest, &guard, &cursor, 0, retained + 1, 4));
            try testing.expectError(error.OutputTooSmall, copy(history.items, oldest, &guard, &cursor, 0, 1, 4));
            try copy(history.items, oldest, &guard, &cursor, 0, 1, 0);
            try testing.expectEqual(0, cursor);
            try testing.expectEqualSlices(u8, &.{ 0xc7, 0xc7, 0xc7 }, &guard);
        }
    }
    try testing.expect(wrapped > 0);
}
