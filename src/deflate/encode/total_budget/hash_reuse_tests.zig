//! The requested-heap ledger adopts retained hash tables and tokens once.
const std = @import("std");
const budget = @import("../total_budget.zig");
const Counting = @import("counting_allocator.zig").CountingAllocator;
const a = std.testing.allocator;
const Wrapper = enum { raw, zlib, gzip };
const split_block_len: usize = 32 * 1024;
/// A multi-horizon adaptive policy: the search scores several splits per
/// block, so the adaptive wire plans far more blocks than it emits.
fn adaptiveSplit(comptime C: type) C.AdaptiveSplitOptions {
    return .{ .min_block_len = 8 * 1024, .max_block_len = 32 * 1024, .sample_len = 4096, .search_step = 8 * 1024 };
}

/// The wire a facade call takes: the best-block stream, the fixed-block
/// stream, the fixed-size split stream of the best blocks, the adaptive split
/// stream of the best blocks, or the best-block stream with a preset
/// dictionary (raw and zlib only).
const Wire = enum { best, fixed, split, adaptive, dictionary };
const dictionary_text = "dictionary history for the requested-heap ledger test; repeated text. " ** 3;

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

fn encodeAlloc(comptime C: type, comptime wrapper: Wrapper, comptime wire: Wire, owner: anytype, input: []const u8, options: C.CompressionOptions) ![]u8 {
    return switch (wrapper) {
        .raw, .zlib => switch (wire) {
            .best => owner.encodeBestWithOptionsReuseAlloc(input, options),
            .fixed => owner.encodeFixedWithOptionsReuseAlloc(input, options),
            .split => owner.encodeBestSplitAlloc(input, split_block_len, options),
            .adaptive => owner.encodeBestAdaptiveSplitAlloc(input, options, adaptiveSplit(C)),
            .dictionary => owner.encodeBestWithDictionaryAlloc(input, dictionary_text, options),
        },
        .gzip => switch (wire) {
            .best => owner.encodeBestWithHeaderReuseAlloc(input, options, .{}),
            .fixed => owner.encodeFixedWithHeaderReuseAlloc(input, options, .{}),
            .split => owner.encodeBestSplitWithHeaderAlloc(input, split_block_len, options, .{}),
            .adaptive => owner.encodeBestAdaptiveSplitWithHeaderAlloc(input, options, adaptiveSplit(C), .{}),
            .dictionary => unreachable,
        },
    };
}

fn encodeAppend(comptime C: type, comptime wrapper: Wrapper, comptime wire: Wire, owner: anytype, out: *std.ArrayList(u8), input: []const u8, options: C.CompressionOptions) !usize {
    return switch (wrapper) {
        .raw, .zlib => switch (wire) {
            .best => owner.encodeBestWithOptionsReuseAppend(out, input, options),
            .fixed => owner.encodeFixedWithOptionsReuseAppend(out, input, options),
            .split, .adaptive, .dictionary => unreachable,
        },
        .gzip => switch (wire) {
            .best => owner.encodeBestWithHeaderReuseAppend(out, input, options, .{}),
            .fixed => owner.encodeFixedWithHeaderReuseAppend(out, input, options, .{}),
            .split, .adaptive, .dictionary => unreachable,
        },
    };
}

pub fn contracts(comptime C: type) !void {
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }) |wrapper| {
        try adoptedAlloc(C, wrapper, .best);
        try adoptedAlloc(C, wrapper, .fixed);
        try adoptedAlloc(C, wrapper, .split);
        try adoptedAlloc(C, wrapper, .adaptive);
        if (wrapper != .gzip) try adoptedAlloc(C, wrapper, .dictionary);
        try adoptedAppend(C, wrapper, .best);
        try adoptedAppend(C, wrapper, .fixed);
        try inherited(C, wrapper);
    }
}

/// A warmed encoder: the retained capacity is the ledger floor, the exact peak
/// is accepted, and a lower cap is refused before any retained byte changes.
fn adoptedAlloc(comptime C: type, comptime wrapper: Wrapper, comptime wire: Wire) !void {
    var count: Counting = .{ .backing = a };
    const caller = count.allocator();
    var owner = Encoder(C, wrapper).init(caller);
    defer owner.deinit();
    const input = try a.alloc(u8, 100_000);
    defer a.free(input);
    fill(input, 1);
    const plain = try C.optionsForZlibLevel(6);
    const warm = try encodeAlloc(C, wrapper, wire, &owner, input, plain);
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
    const observed = try encodeAlloc(C, wrapper, wire, &owner, input, options);
    try std.testing.expectEqualSlices(u8, expected, observed);
    try std.testing.expectEqual(count.peak, profile.peak_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const required = profile.peak_requested_bytes;
    caller.free(observed);
    try std.testing.expectEqual(retained, count.live);

    profile.reset();
    options.max_total_working_memory = required;
    const accepted = try encodeAlloc(C, wrapper, wire, &owner, input, options);
    try std.testing.expectEqualSlices(u8, expected, accepted);
    try std.testing.expectEqual(required, profile.peak_requested_bytes);
    caller.free(accepted);
    try std.testing.expectEqual(retained, count.live);

    options.max_total_working_memory = required - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, wire, &owner, input, options));
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(retained, count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);

    options.max_total_working_memory = budget.control_bytes + retained - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, wire, &owner, input, options));
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(retained, count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

/// The append form also adopts the caller's output capacity and keeps the
/// caller's prefix through every refusal.
fn adoptedAppend(comptime C: type, comptime wrapper: Wrapper, comptime wire: Wire) !void {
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
    _ = try encodeAppend(C, wrapper, wire, &owner, &out, input, plain);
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
    try std.testing.expectEqual(expected.len, try encodeAppend(C, wrapper, wire, &owner, &out, input, options));
    try std.testing.expectEqualSlices(u8, expected, out.items[6..]);
    try std.testing.expectEqual(count.peak, profile.peak_requested_bytes);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const required = profile.peak_requested_bytes;
    out.shrinkRetainingCapacity(6);
    try std.testing.expectEqual(floor, count.live);

    options.max_total_working_memory = required;
    out.clearRetainingCapacity();
    try out.appendSlice(caller, "prefix");
    try std.testing.expectEqual(expected.len, try encodeAppend(C, wrapper, wire, &owner, &out, input, options));
    try std.testing.expectEqualSlices(u8, expected, out.items[6..]);
    out.shrinkRetainingCapacity(6);

    options.max_total_working_memory = required - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAppend(C, wrapper, wire, &owner, &out, input, options));
    try std.testing.expectEqualStrings("prefix", out.items);
    try std.testing.expectEqual(retained, owner.retainedHashScratchCapacity());
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);

    options.max_total_working_memory = budget.control_bytes + retained - 1;
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAppend(C, wrapper, wire, &owner, &out, input, options));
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
    inline for (.{ Wire.best, Wire.fixed, Wire.split, Wire.adaptive }) |wire| {
        const encoded = try encodeAlloc(C, wrapper, wire, &owner, input, options);
        lease.allocator().free(encoded);
    }
    if (wrapper != .gzip) {
        const encoded = try encodeAlloc(C, wrapper, .dictionary, &owner, input, options);
        lease.allocator().free(encoded);
    }
    const retained = count.live;
    try std.testing.expect(retained > 0);
    try std.testing.expectError(error.OutOfMemory, lease.allocator().alloc(u8, 64 * 1024 * 1024));
    try std.testing.expect(lease.snapshot().hit_limit);
    inline for (.{ Wire.best, Wire.fixed, Wire.split, Wire.adaptive }) |wire| {
        try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, wire, &owner, input, options));
        try std.testing.expectEqual(retained, count.live);
    }
    if (wrapper != .gzip) {
        try std.testing.expectError(error.WorkingMemoryLimitExceeded, encodeAlloc(C, wrapper, .dictionary, &owner, input, options));
        try std.testing.expectEqual(retained, count.live);
    }
    owner.deinit();
    lease.deinit();
    try std.testing.expectEqual(@as(usize, 0), count.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}
