const std = @import("std");

/// Independent physical requested-byte accounting with forced moving growth.
/// Input, observer and decoder verification are outside this allocator.
const Ledger = struct {
    backing: std.mem.Allocator,
    live: usize = 0,
    peak: usize = 0,
    fn allocator(self: *Ledger) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(raw: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Ledger = @ptrCast(@alignCast(raw));
        const result = self.backing.rawAlloc(len, alignment, address) orelse return null;
        self.live += len;
        self.peak = @max(self.peak, self.live);
        return result;
    }
    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }
    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }
    fn free(raw: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        const self: *Ledger = @ptrCast(@alignCast(raw));
        std.debug.assert(memory.len <= self.live);
        self.live -= memory.len;
        self.backing.rawFree(memory, alignment, address);
    }
};

fn success(comptime Codec: type, input: []const u8, expected: []const u8, limit: ?usize) !usize {
    const P = Codec.BrTestSupport.PreparedJoint;
    P.resetCounters();
    var ledger: Ledger = .{ .backing = std.testing.allocator };
    var profile: Codec.EncodeMemoryProfile = .{};
    {
        const wire = try Codec.encodePlannedStreamWithOptionsAlloc(ledger.allocator(), input, .{ .quality = 11, .window_bits = 16, .max_total_working_memory = limit, .memory_profile = &profile });
        defer ledger.allocator().free(wire);
        try std.testing.expectEqualSlices(u8, expected, wire);
        try std.testing.expect(profile.available);
        try std.testing.expectEqual(limit, profile.limit);
        try std.testing.expectEqual(ledger.peak, profile.peak_requested_bytes);
        try std.testing.expectEqual(wire.len, ledger.live);
        try std.testing.expectEqual(0, profile.live_requested_bytes);
        if (P.counters().models_reused == 0) return error.BudgetModelNotReached;
        if (P.counters().common_reused == 0) return error.BudgetCommonNotReached;
    }
    try std.testing.expectEqual(0, ledger.live);
    return ledger.peak;
}

pub fn run(comptime Codec: type, input: []const u8) !void {
    const allocator = std.testing.allocator;
    const expected = try Codec.encodePlannedStreamWithOptionsAlloc(allocator, input, .{ .quality = 11, .window_bits = 16 });
    defer allocator.free(expected);
    const peak = try success(Codec, input, expected, null);
    try std.testing.expect(peak > 0);
    try std.testing.expectEqual(peak, try success(Codec, input, expected, peak));
    var ledger: Ledger = .{ .backing = allocator };
    var profile: Codec.EncodeMemoryProfile = .{};
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, Codec.encodePlannedStreamWithOptionsAlloc(ledger.allocator(), input, .{ .quality = 11, .window_bits = 16, .max_total_working_memory = peak - 1, .memory_profile = &profile }));
    try std.testing.expectEqual(0, ledger.live);
    try std.testing.expectEqual(0, profile.live_requested_bytes);
    try std.testing.expect(ledger.peak <= peak - 1);
    try std.testing.expectEqual(peak, try success(Codec, input, expected, peak));
}
