//! Fixtures shared by the tests of the legacy decoders.
//!
//! Each fixture is a frame that the command line tool of one zstd release
//! wrote, stored as hex, with the length and the XXH64 of its source.

const std = @import("std");

pub const allocator = std.testing.allocator;

pub const Fixture = struct {
    name: []const u8,
    output_len: usize,
    output_hash: u64,
};

pub fn decodeHex(comptime name: []const u8) ![]u8 {
    const hex = std.mem.trim(u8, @embedFile("testdata/" ++ name), " \r\n\t");
    const bytes = try allocator.alloc(u8, hex.len / 2);
    errdefer allocator.free(bytes);
    _ = try std.fmt.hexToBytes(bytes, hex);
    return bytes;
}

pub fn expectHash(expected: u64, data: []const u8) !void {
    try std.testing.expectEqual(expected, std.hash.XxHash64.hash(0, data));
}

/// Every prefix of a frame is rejected: a frame without its end is not a
/// frame.
pub fn expectPrefixesRejected(comptime decode: fn ([]const u8, []u8) anyerror!usize, wire: []const u8, output: []u8) !void {
    var cut: usize = 0;
    while (cut < wire.len) : (cut += 1) {
        try std.testing.expectError(error.TruncatedFrame, decode(wire[0..cut], output));
    }
}
