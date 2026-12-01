//! Conservative successor lookahead contracts, independent of entropy kernels.
const std = @import("std");

fn block(storage: []u8, kind: u2, payload: []const u8) []const u8 {
    std.mem.writeInt(u24, storage[0..3], (@as(u24, @intCast(payload.len)) << 3) | (@as(u24, kind) << 1) | 1, .little);
    @memcpy(storage[3..][0..payload.len], payload);
    return storage[0 .. 3 + payload.len];
}

pub fn check(comptime may_use: anytype) !void {
    var storage: [32]u8 = undefined;
    // Empty Raw literals, one sequence and a mode byte. This tests only the
    // successor proof boundary; entropy payload validation remains the decoder's.
    for (0..256) |value| {
        const mode: u8 = @intCast(value);
        const payload = [_]u8{ 0, 1, mode };
        const encoded = block(&storage, 2, &payload);
        const repeats = mode >> 6 == 3 or ((mode >> 4) & 3) == 3 or ((mode >> 2) & 3) == 3;
        const expected = mode & 3 != 0 or repeats;
        try std.testing.expectEqual(expected, may_use(encoded, 0));
    }
    // Either length form for a nonzero sequence count preserves the same
    // mode boundary; incomplete multi-byte counts retain the prior state.
    for ([_][]const u8{
        &.{ 0, 0x80, 1, 0xa8 },
        &.{ 0, 0xff, 1, 0, 0xa8 },
        &.{ 0x19, 0x55, 1, 0xa8 }, // Three RLE literals, one wire byte.
    }) |payload| {
        const encoded = block(&storage, 2, payload);
        try std.testing.expect(!may_use(encoded, 0));
        for (0..encoded.len) |length|
            try std.testing.expect(may_use(encoded[0..length], 0));
    }
    for ([_][]const u8{
        &.{},             &.{0},            &.{ 0, 1 }, &.{ 0, 0x80 }, &.{ 0, 0xff },
        &.{ 0, 0xff, 1 }, &.{ 0, 0, 0xa8 },
        &.{ 0x78, 0x55, 1, 0xa8 }, // Raw literals exceed available payload.
        &.{2}, // Incomplete compressed literals header.
    }) |payload| {
        const encoded = block(&storage, 2, payload);
        try std.testing.expect(may_use(encoded, 0));
    }
    for ([_]u2{ 0, 1, 3 }) |kind| {
        const encoded = block(&storage, kind, &.{ 0, 1, 0xa8 });
        try std.testing.expect(may_use(encoded, 0));
    }
    try std.testing.expect(may_use(&.{}, 0));
    try std.testing.expect(may_use(&.{}, 1));
    try std.testing.expect(may_use(&.{}, std.math.maxInt(usize)));
    const encoded = block(&storage, 2, &.{ 0, 1, 0xa8 });
    try std.testing.expect(may_use(encoded, encoded.len));
    try std.testing.expect(may_use(encoded, encoded.len + 1));
}

pub fn checkFrameDecoders(comptime decode_into: anytype, comptime Reusable: type, frame: []const u8, expected: []const u8) !void {
    const storage = try std.testing.allocator.alloc(u8, expected.len + 32);
    defer std.testing.allocator.free(storage);
    @memset(storage, 0xa5);
    const output = storage[16..][0..expected.len];
    @memset(output, 0x3c);
    try std.testing.expectEqual(expected.len, try decode_into(frame, output));
    try std.testing.expectEqualSlices(u8, expected, output);
    try std.testing.expect(std.mem.allEqual(u8, storage[0..16], 0xa5));
    try std.testing.expect(std.mem.allEqual(u8, storage[16 + expected.len ..], 0xa5));
    var reusable = Reusable.init(std.testing.allocator);
    defer reusable.deinit();
    for ([_]u8{ 0x96, 0x69 }) |poison| {
        @memset(output, poison);
        try std.testing.expectEqual(expected.len, try reusable.decodeIntoSlice(frame, output));
        try std.testing.expectEqualSlices(u8, expected, output);
        try std.testing.expect(std.mem.allEqual(u8, storage[0..16], 0xa5));
        try std.testing.expect(std.mem.allEqual(u8, storage[16 + expected.len ..], 0xa5));
    }
}
