const std = @import("std");
const t = std.testing;

pub fn payload(allocator: std.mem.Allocator, length: usize, alphabet: usize, base: u8, seed: u32) ![]u8 {
    const bytes = try allocator.alloc(u8, length);
    for (bytes, 0..) |*byte, index| byte.* = @intCast(@as(usize, base) + index % alphabet);
    var state = seed;
    var index = bytes.len;
    while (index > 1) {
        index -= 1;
        state = state *% 1664525 +% 1013904223;
        const other = (state >> 8) % (index + 1);
        std.mem.swap(u8, &bytes[index], &bytes[other]);
    }
    return bytes;
}

fn compare(comptime Api: type, bytes: []const u8, last: bool, previous: ?Api.HuffmanPlan) !Api.Fallback.Plan {
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(t.allocator);
    var actual: std.ArrayList(u8) = .empty;
    defer actual.deinit(t.allocator);
    try old.appendSlice(t.allocator, "prefix");
    try actual.appendSlice(t.allocator, "prefix");
    var old_previous = previous;
    if (!try Api.legacyHuffman(t.allocator, &old, bytes, last, &old_previous)) try Api.raw(t.allocator, &old, bytes, last);
    const plan = try Api.prepare(bytes, if (previous) |*value| value else null);
    // Once exact capacity is prepared, winner emission must not allocate.
    try actual.ensureUnusedCapacity(t.allocator, plan.wireBytes());
    var forbidden = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try Api.append(forbidden.allocator(), &actual, bytes, last, &plan);
    try t.expect(!forbidden.has_induced_failure);
    try t.expectEqual(plan.wireBytes(), actual.items.len - 6);
    try t.expectEqualSlices(u8, old.items, actual.items);
    const actual_previous = if (plan.nextHuffman()) |value| @as(?Api.HuffmanPlan, value) else previous;
    try Api.expectHuffman(old_previous, actual_previous);
    return plan;
}

pub fn boundaries(comptime Api: type) !void {
    var huffman: usize = 0;
    var direct: usize = 0;
    var fse: usize = 0;
    for ([_]usize{ 0, 1, 63, 64, 65, 66, 67, 1023, 1024, 1025, 1026, 1027, 16383, 16384, 16385, 32769, 131072 }) |length| {
        for ([_]u8{ 0, 192 }) |base| {
            const bytes = try payload(t.allocator, length, 8, base, 0x4984ab12);
            defer t.allocator.free(bytes);
            for ([_]bool{ false, true }) |last| {
                const plan = try compare(Api, bytes, last, null);
                if (std.meta.activeTag(plan) == .huffman) {
                    huffman += 1;
                    switch (plan.huffman.tree) {
                        .direct => direct += 1,
                        .fse => fse += 1,
                        .reused => return error.TestUnexpectedResult,
                    }
                    try t.expectEqual(@as(usize, if (length <= 1023) 1 else 4), plan.huffman.stream_count);
                    try t.expect(plan.huffman.payload_bytes < length);
                    var frame: std.ArrayList(u8) = .empty;
                    defer frame.deinit(t.allocator);
                    try Api.frameHeader(t.allocator, &frame, @intCast(length), .{ .content_checksum = false });
                    try Api.append(t.allocator, &frame, bytes, last, &plan);
                    if (!last) try Api.raw(t.allocator, &frame, "", true);
                    const decoded = try Api.decode(t.allocator, frame.items);
                    defer t.allocator.free(decoded);
                    try t.expectEqualSlices(u8, bytes, decoded);
                }
            }
        }
    }
    try t.expect(huffman != 0 and direct != 0 and fse != 0);
}

pub fn treeless(comptime Api: type) !void {
    const first = try payload(t.allocator, 1024, 4, 0, 0x8126da3b);
    defer t.allocator.free(first);
    const second = try payload(t.allocator, 1040, 4, 0, 0x291d3c12);
    defer t.allocator.free(second);
    const initial = try compare(Api, first, false, null);
    try t.expect(std.meta.activeTag(initial) == .huffman);
    const prior = initial.nextHuffman().?;
    const next = try compare(Api, second, true, prior);
    try t.expect(std.meta.activeTag(next) == .huffman and std.meta.activeTag(next.huffman.tree) == .reused);
    try t.expectEqual(@as(usize, 0), next.huffman.tree_bytes);
    try t.expectEqual(@as(u32, 260), next.huffman.literal_plan.frequencies[0]);
    try t.expectEqual(@as(u32, 256), prior.frequencies[0]);
    var frame: std.ArrayList(u8) = .empty;
    defer frame.deinit(t.allocator);
    try Api.frameHeader(t.allocator, &frame, @intCast(first.len + second.len), .{ .content_checksum = false });
    try Api.append(t.allocator, &frame, first, false, &initial);
    try Api.append(t.allocator, &frame, second, true, &next);
    const decoded = try Api.decode(t.allocator, frame.items);
    defer t.allocator.free(decoded);
    try t.expectEqualSlices(u8, first, decoded[0..first.len]);
    try t.expectEqualSlices(u8, second, decoded[first.len..]);
}

pub fn fseAndHeaders(comptime Api: type) !void {
    const active = [_]u32{
        4,  6,  8,  17, 17, 20, 23, 23, 34, 43, 36, 48, 59, 50, 69, 62, 65, 60, 69, 60, 66, 58, 58, 63, 44, 59, 87,
        54, 58, 79, 70, 71, 75, 57, 70, 59, 69, 60, 69, 56, 32, 50, 36, 51, 49, 35, 36, 36, 24, 16, 20, 12, 4,  2,
    };
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(t.allocator);
    for (active, 89..) |count, symbol| for (0..count) |_| try bytes.append(t.allocator, @intCast(symbol));
    var state: u32 = 0x13743928;
    var index = bytes.items.len;
    while (index > 1) {
        index -= 1;
        state = state *% 1664525 +% 1013904223;
        const other = (state >> 8) % (index + 1);
        std.mem.swap(u8, &bytes.items[index], &bytes.items[other]);
    }
    const plan = try compare(Api, bytes.items, true, null);
    try t.expect(std.meta.activeTag(plan) == .huffman and std.meta.activeTag(plan.huffman.tree) == .fse);
    try t.expectEqual(@as(u8, 6), plan.huffman.tree.fse.metadata.table.table_log);
    for ([_]struct { regenerated: usize, compressed: usize }{
        .{ .regenerated = 1023, .compressed = 1023 },
        .{ .regenerated = 1024, .compressed = 1024 },
        .{ .regenerated = 16383, .compressed = 16383 },
        .{ .regenerated = 16384, .compressed = 16384 },
        .{ .regenerated = 131072, .compressed = 65537 },
    }) |shape| for ([_]bool{ false, true }) |reused| {
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(t.allocator);
        try t.expect((try Api.headerReference(t.allocator, &old, shape.regenerated, shape.compressed, reused)) != null);
        var actual: std.ArrayList(u8) = .empty;
        defer actual.deinit(t.allocator);
        const size = try Api.headerLen(shape.regenerated, shape.compressed);
        try actual.ensureUnusedCapacity(t.allocator, size);
        try Api.headerPrepared(t.failing_allocator, &actual, shape.regenerated, shape.compressed, size, reused);
        try t.expectEqualSlices(u8, old.items, actual.items);
    };
}

pub fn elevenBitStreams(comptime Api: type) !void {
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(t.allocator);
    for ([_]usize{ 1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 4096 }, 0..) |count, symbol|
        for (0..count) |_| try source.append(t.allocator, @intCast(symbol));
    const plan = Api.planFromBlock(source.items) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(u8, 11), plan.bit_counts[0]);
    const bytes: [1027]u8 = @splat(0);
    for (0..68) |length| {
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(t.allocator);
        try Api.streamReference(t.allocator, &old, bytes[0..length], &plan);
        var actual: std.ArrayList(u8) = .empty;
        defer actual.deinit(t.allocator);
        const exact = (length * 11 + 1 + 7) / 8;
        try actual.ensureUnusedCapacity(t.allocator, exact);
        try Api.streamPrepared(&actual, bytes[0..length], &plan, exact);
        try t.expectEqualSlices(u8, old.items, actual.items);
    }
    for ([_]usize{ 1023, 1024, 1025, 1026, 1027 }) |length| {
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(t.allocator);
        try Api.streamReference(t.allocator, &old, bytes[0..length], &plan);
        var actual: std.ArrayList(u8) = .empty;
        defer actual.deinit(t.allocator);
        const exact = (length * 11 + 1 + 7) / 8;
        try actual.ensureUnusedCapacity(t.allocator, exact);
        try Api.streamPrepared(&actual, bytes[0..length], &plan, exact);
        try t.expectEqualSlices(u8, old.items, actual.items);
    }
}
