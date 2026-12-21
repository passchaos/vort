const std = @import("std");
const zstd = @import("../../zstd.zig");

/// The six- and nine-literal fixtures have a marker-only fourth stream.
/// A seventh literal puts one symbol in that stream.
pub fn check() !void {
    var reusable = zstd.NativeFrameDecoder.init(std.testing.allocator);
    defer reusable.deinit();
    inline for (.{
        .{
            .streams = [4]u8{ 0x04, 0x05, 0x06, 0x01 },
            .literals = [_]u8{ 0, 0, 0, 1, 1, 0 },
        },
        .{
            .streams = [4]u8{ 0x09, 0x0d, 0x0e, 0x01 },
            .literals = [_]u8{ 0, 0, 1, 1, 0, 1, 1, 1, 0 },
        },
        .{
            .streams = [4]u8{ 0x04, 0x05, 0x06, 0x03 },
            .literals = [_]u8{ 0, 0, 0, 1, 1, 0, 1 },
        },
    }) |fixture| {
        // The leading RLE block makes the known-size frame window large
        // enough for the 16-byte compressed block that follows it.
        const prefix = [_]u8{0x7f} ** 16;
        const expected = prefix ++ fixture.literals;
        const rle_block = [_]u8{ 0x82, 0, 0, 0x7f };
        const last_block = [_]u8{ 0x85, 0, 0 };
        const literal_header = [_]u8{ (fixture.literals.len << 4) | 6, 0, 3 };
        const huffman_tree = [_]u8{ 0x80, 0x10 };
        const jump_table = [_]u8{ 1, 0, 1, 0, 1, 0 };
        const payload = literal_header ++ huffman_tree ++ jump_table ++ fixture.streams ++ [_]u8{0};

        for ([_][2]u8{ .{ 0x20, expected.len }, .{ 0, 0 } }) |frame_header| {
            const frame = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd } ++ frame_header ++ rle_block ++ last_block ++ payload;
            try std.testing.expectEqual(@as(u64, expected.len), try zstd.decodedFrameSize(&frame));
            const decoded = try zstd.decodeFrameAlloc(std.testing.allocator, &frame);
            defer std.testing.allocator.free(decoded);
            try std.testing.expectEqualSlices(u8, &expected, decoded);

            var buffer: [expected.len]u8 = undefined;
            try std.testing.expectEqual(expected.len, try zstd.decodeFrameInto(&frame, &buffer));
            try std.testing.expectEqualSlices(u8, &expected, &buffer);
            @memset(&buffer, 0xa5);
            try std.testing.expectEqual(expected.len, try reusable.decodeIntoSlice(&frame, &buffer));
            try std.testing.expectEqualSlices(u8, &expected, &buffer);
        }
    }
}
