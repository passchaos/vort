//! Metadata-only policy fixtures; actual tree/wire oracles live in wire.zig.
const std = @import("std");
const fallback = @import("../literal_fallback.zig");

fn Codec(comptime symbol: u8, comptime width: u8, comptime sizes: [2]?usize) type {
    return struct {
        pub const Error = std.mem.Allocator.Error || error{ CorruptFrame, IntegerOverflow, UnsupportedZstdFeature };
        pub const HuffmanPlan = struct { max_symbol: u8, frequencies: [256]u32 = @splat(0), bit_counts: [256]u8 = @splat(0), codes: [256]u16 = @splat(0) };
        pub const FsePlan = struct { header_bytes: usize, symbol_bytes: usize, table: struct { table_log: u8 } };
        pub const max_direct_symbol = 128;
        pub fn plan(block: []const u8) ?HuffmanPlan {
            var value: HuffmanPlan = .{ .max_symbol = symbol };
            value.frequencies[0] = @intCast(block.len);
            value.bit_counts[0] = width;
            return value;
        }
        pub fn rawWireBytes(block: []const u8) usize {
            return 3 + block.len;
        }
        pub fn rejectRepeatedPattern(_: []const u8) bool {
            return false;
        }
        pub fn sameTree(_: *const HuffmanPlan, _: *const HuffmanPlan) bool {
            return true;
        }
        pub fn explicitWeight(_: *const HuffmanPlan, _: u8) u4 {
            return 0;
        }
        pub fn prepareFse(_: []const u8, _: *const [16]u32, _: u8, log: u8) Error!?FsePlan {
            return if (sizes[log - 5]) |size| .{ .header_bytes = 0, .symbol_bytes = size, .table = .{ .table_log = log } } else null;
        }
        pub fn headerBytes(_: usize, _: usize) Error!usize {
            return 3;
        }
    };
}

pub fn run() !void {
    const bytes: [64]u8 = @splat(0);
    const direct = try fallback.Fallback(Codec(15, 1, .{ 8, 8 })).prepare(&bytes, null);
    try std.testing.expect(std.meta.activeTag(direct) == .huffman and std.meta.activeTag(direct.huffman.tree) == .direct);
    const first = try fallback.Fallback(Codec(200, 1, .{ 8, 8 })).prepare(&bytes, null);
    try std.testing.expect(std.meta.activeTag(first) == .huffman and std.meta.activeTag(first.huffman.tree) == .fse);
    try std.testing.expectEqual(@as(u8, 5), first.huffman.tree.fse.metadata.table.table_log);
    const second = try fallback.Fallback(Codec(200, 1, .{ 8, 7 })).prepare(&bytes, null);
    try std.testing.expectEqual(@as(u8, 6), second.huffman.tree.fse.metadata.table.table_log);
    // header3 + tree3 + stream57 + sequenceCount1 = block64: raw wins equality.
    const raw = try fallback.Fallback(Codec(3, 7, .{ null, null })).prepare(&bytes, null);
    try std.testing.expect(std.meta.activeTag(raw) == .raw);
    try std.testing.expectEqual(@as(usize, 67), raw.wireBytes());
}
