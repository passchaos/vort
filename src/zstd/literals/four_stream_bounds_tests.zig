const std = @import("std");

/// Each source has exactly two one-bit symbols, except for the shorter final
/// stream. Exercise the cursor's progress contract independently of the tree.
pub fn check(comptime Cursor: type, comptime readBits: anytype) !void {
    const streams = [4][]const u8{ "\x04", "\x05", "\x06", "\x03" };
    const Reader = @FieldType(Cursor, "reader");
    var cursor: Cursor = .{
        .streams = .{ .four = streams },
        .reader = try Reader.init(streams[0]),
        .segment_len = 2,
    };
    const expected = [_]u8{ 0, 0, 0, 1, 1, 0, 1 };
    for (expected, 0..) |symbol, index| {
        try cursor.prepareSymbol(index);
        try std.testing.expectEqual(@as(u2, @intCast(index / 2)), cursor.stream_index);
        try std.testing.expectEqual(symbol, try cursor.reader.read(1));
        try cursor.finishRun(index + 1, expected.len);
        if (index == 0) {
            // One bit remains. An incomplete symbol must stay within its own stream.
            var unfinished = cursor;
            try std.testing.expectError(error.CorruptFrame, readBits(&unfinished, 2));
            try std.testing.expectEqual(cursor.stream_index, unfinished.stream_index);
            try std.testing.expectEqual(cursor.reader.available(), unfinished.reader.available());
            // The caller cannot finish the segment with unread bits.
            try std.testing.expectError(error.CorruptFrame, cursor.finishRun(2, expected.len));
        }
        if (index == 1) {
            // Advancing with an incorrect symbol count must keep both readers intact.
            for ([_]usize{ 1, 3 }) |position| {
                try std.testing.expectError(error.CorruptFrame, cursor.prepareSymbol(position));
                try std.testing.expectEqual(@as(u2, 0), cursor.stream_index);
                try std.testing.expectEqual(@as(usize, 0), cursor.reader.available());
            }
        }
    }
}
