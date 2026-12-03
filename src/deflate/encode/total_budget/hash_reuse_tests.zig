//! The requested-heap ledger adopts retained hash tables and tokens once.
const std = @import("std");
const budget = @import("../total_budget.zig");
const Counting = @import("counting_allocator.zig").CountingAllocator;
const a = std.testing.allocator;
const Wrapper = enum { raw, zlib, gzip };

fn Encoder(comptime C: type, comptime wrapper: Wrapper) type {
    return switch (wrapper) {
        .raw => C.RawDeflateEncoder,
        .zlib => C.ZlibEncoder,
        .gzip => C.GzipEncoder,
    };
}

fn fill(input: []u8, seed: u32) void {
    for (input, 0..) |*byte, i| byte.* = @truncate((i * 7 + i / 211) % 200 + 20 + seed % 7);
}

fn encodeAlloc(comptime C: type, comptime wrapper: Wrapper, comptime best: bool, owner: anytype, input: []const u8, options: C.CompressionOptions) ![]u8 {
    return switch (wrapper) {
        .raw, .zlib => if (best) owner.encodeBestWithOptionsReuseAlloc(input, options) else owner.encodeFixedWithOptionsReuseAlloc(input, options),
        .gzip => if (best) owner.encodeBestWithHeaderReuseAlloc(input, options, .{}) else owner.encodeFixedWithHeaderReuseAlloc(input, options, .{}),
    };
}

fn encodeAppend(comptime C: type, comptime wrapper: Wrapper, comptime best: bool, owner: anytype, out: *std.ArrayList(u8), input: []const u8, options: C.CompressionOptions) !usize {
    return switch (wrapper) {
        .raw, .zlib => if (best) owner.encodeBestWithOptionsReuseAppend(out, input, options) else owner.encodeFixedWithOptionsReuseAppend(out, input, options),
        .gzip => if (best) owner.encodeBestWithHeaderReuseAppend(out, input, options, .{}) else owner.encodeFixedWithHeaderReuseAppend(out, input, options, .{}),
    };
}

pub fn contracts(comptime C: type) !void {
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }) |wrapper| {
        try adoptedAlloc(C, wrapper, true);
        try adoptedAlloc(C, wrapper, false);
        try adoptedAppend(C, wrapper, true);
        try adoptedAppend(C, wrapper, false);
        try inherited(C, wrapper);
    }
}

/// A warmed encoder: the retained capacity is the ledger floor, the exact peak
/// is accepted, and a lower cap is refused before any retained byte changes.
fn adoptedAlloc(comptime C: type, comptime wrapper: Wrapper, comptime best: bool) !void {
    var count: Counting = .{ .backing = a };
    const caller = count.allocator();
    var owner = Encoder(C, wrapper).init(caller);
    defer owner.deinit();
    const input = try a.alloc(u8, 100_000);
    defer a.free(input);
    fill(input, 1);
    const plain = try C.optionsForZlibLevel(6);
    const warm = try encodeAlloc(C, wrapper, best, &owner, input, plain);
    const expected = try a.dupe(u8, warm);
    defer a.free(expected);
    caller.free(warm);
    const retained = owner.retainedHashScratchCapacity();
    try std.testing.expect(retained > 0);
    try std.testing.expectEqual(retained, count.live);

    var profile: C.EncodeMemoryProfile = .{};
    var options = plain;
    options.memory_profile = &profile;
    count.peak = count.live;
    const observed = try encodeAlloc(C, wrapper, best, &owner, input, options);
    try std.testing.expectEqualSlices(u8, expected, observed);
    try std.testing.expectEqual(count.peak, profile.peak_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const required = profile.peak_requested_bytes;
    caller.free(observed);
    try std.testing.expectEqual(retained, count.live);

    profile.reset();
    options.max_total_working_memory = required;
    const accepted = try encodeAlloc(C, wrapper, best, &owner, input, options);
    try std.testing.expectEqualSlices(u8, expected, accepted);
    try std.testing.expectEqual(required, profile.peak_requested_bytes);
    caller.free(accepted);
    try std.testing.expectEqual(retained, count.live);

    options.max_total_working_memory = required - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, best, &owner, input, options));
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(retained, count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);

    options.max_total_working_memory = budget.control_bytes + retained - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, best, &owner, input, options));
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(retained, count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

/// The append form also adopts the caller's output capacity and keeps the
/// caller's prefix through every refusal.
fn adoptedAppend(comptime C: type, comptime wrapper: Wrapper, comptime best: bool) !void {
    var count: Counting = .{ .backing = a };
    const caller = count.allocator();
    var owner = Encoder(C, wrapper).init(caller);
    defer owner.deinit();
    const input = try a.alloc(u8, 100_000);
    defer a.free(input);
    fill(input, 1);
    const plain = try C.optionsForZlibLevel(6);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(caller);
    try out.appendSlice(caller, "prefix");
    _ = try encodeAppend(C, wrapper, best, &owner, &out, input, plain);
    const expected = try a.dupe(u8, out.items[6..]);
    defer a.free(expected);
    out.clearRetainingCapacity();
    try out.appendSlice(caller, "prefix");
    const retained = owner.retainedHashScratchCapacity();
    try std.testing.expect(retained > 0);
    const floor = retained + out.capacity;
    try std.testing.expectEqual(floor, count.live);

    var profile: C.EncodeMemoryProfile = .{};
    var options = plain;
    options.memory_profile = &profile;
    count.peak = count.live;
    try std.testing.expectEqual(expected.len, try encodeAppend(C, wrapper, best, &owner, &out, input, options));
    try std.testing.expectEqualSlices(u8, expected, out.items[6..]);
    try std.testing.expectEqual(count.peak, profile.peak_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const required = profile.peak_requested_bytes;
    out.shrinkRetainingCapacity(6);
    try std.testing.expectEqual(floor, count.live);

    options.max_total_working_memory = required;
    out.clearRetainingCapacity();
    try out.appendSlice(caller, "prefix");
    try std.testing.expectEqual(expected.len, try encodeAppend(C, wrapper, best, &owner, &out, input, options));
    try std.testing.expectEqualSlices(u8, expected, out.items[6..]);
    out.shrinkRetainingCapacity(6);

    options.max_total_working_memory = required - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAppend(C, wrapper, best, &owner, &out, input, options));
    try std.testing.expectEqualStrings("prefix", out.items);
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);

    options.max_total_working_memory = budget.control_bytes + retained - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAppend(C, wrapper, best, &owner, &out, input, options));
    try std.testing.expectEqualStrings("prefix", out.items);
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

/// Under an outer lease the reuse methods inherit its policy and refuse once
/// the outer operation has hit its limit.
fn inherited(comptime C: type, comptime wrapper: Wrapper) !void {
    var count: Counting = .{ .backing = a };
    var profile: C.EncodeMemoryProfile = .{};
    var lease = try budget.Lease.init(count.allocator(), budget.control_bytes + 4 * 1024 * 1024, &profile, 0);
    var owner = Encoder(C, wrapper).init(lease.allocator());
    // The same profile makes the reuse methods enter the ledger and inherit
    // the outer lease instead of opening a policy of their own.
    var options = try C.optionsForZlibLevel(6);
    options.memory_profile = &profile;
    const input = try a.alloc(u8, 100_000);
    defer a.free(input);
    fill(input, 1);
    const first = try encodeAlloc(C, wrapper, true, &owner, input, options);
    lease.allocator().free(first);
    const second = try encodeAlloc(C, wrapper, false, &owner, input, options);
    lease.allocator().free(second);
    const retained = count.live;
    try std.testing.expect(retained > 0);
    try std.testing.expectError(error.OutOfMemory, lease.allocator().alloc(u8, 64 * 1024 * 1024));
    try std.testing.expect(lease.snapshot().hit_limit);
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, true, &owner, input, options));
    try std.testing.expectEqual(retained, count.live);
    owner.deinit();
    lease.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}
