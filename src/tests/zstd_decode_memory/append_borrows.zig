const std = @import("std");
const h = @import("helpers.zig");
const control_bytes = @import("../../zstd/decode/budget.zig").control_bytes;

// One 96-byte RLE frame, then a raw frame carrying "done".
const repeated = "\x28\xb5\x2f\xfd\x20\x60\x03\x03\x00" ++ "A";
const stream = repeated ++ "\x28\xb5\x2f\xfd\x20\x04\x21\x00\x00done";
const plain = "A" ** 96 ++ "done";

pub fn contracts(comptime Z: type) !void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(h.a);
    try out.ensureTotalCapacityPrecise(h.a, 3 + plain.len + stream.len);
    out.appendSliceAssumeCapacity("old");
    const start = out.items.len;
    const base = control_bytes + out.capacity;
    const borrowed = out.allocatedSlice()[start + 12 ..][0..stream.len];
    @memcpy(borrowed, stream);
    var profile: Z.DecodeMemoryProfile = .{};
    var options: Z.FrameDecodeOptions = .{ .memory_profile = &profile, .max_total_working_memory = base + plain.len - 1 };
    try std.testing.expectError(error.WorkingMemoryLimitExceeded, Z.decodeFrameAppendWithOptions(h.a, &out, borrowed, options));
    try std.testing.expectEqualStrings("old", out.items);
    try std.testing.expectEqualSlices(u8, stream, borrowed);
    options.max_total_working_memory = base + plain.len;
    try std.testing.expectEqual(plain.len, try Z.decodeFrameAppendWithOptions(h.a, &out, borrowed, options));
    try std.testing.expectEqualStrings("old" ++ plain, out.items);
    try std.testing.expectEqual(base + plain.len, profile.peak_requested_bytes);

    // The compressed input can live in the same allocation immediately
    // after the append destination. This placement needs no staging.
    out.items.len = start;
    const adjacent = out.allocatedSlice()[start + plain.len ..][0..stream.len];
    @memcpy(adjacent, stream);
    profile.reset();
    options.max_total_working_memory = base;
    try std.testing.expectEqual(plain.len, try Z.decodeFrameAppendWithOptions(h.a, &out, adjacent, options));
    try std.testing.expectEqualStrings("old" ++ plain, out.items);
    try std.testing.expectEqual(base, profile.peak_requested_bytes);
    try dictionary(Z);
}

fn dictionary(comptime Z: type) !void {
    const bytes = try h.hexAlloc(@embedFile("../../zstd/testdata/libzstd-trained-repeat.dict.hex"));
    defer h.a.free(bytes);
    const frame = try h.hexAlloc(@embedFile("../../zstd/testdata/libzstd-trained-repeat.frame.hex"));
    defer h.a.free(frame);
    const reference_dict = try Z.NativeDictionary.initFromStandardDictionary(bytes);
    const payload = try Z.decodeFrameAllocWithOptions(h.a, frame, .{ .dictionary = reference_dict.dictionary });
    defer h.a.free(payload);
    try std.testing.expectEqual(@as(usize, 2304), payload.len);
    const joined = try std.mem.concat(h.a, u8, &.{ repeated, frame });
    defer h.a.free(joined);
    const decoded_len = 96 + payload.len;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(h.a);
    try out.ensureTotalCapacityPrecise(h.a, 3 + decoded_len);
    out.appendSliceAssumeCapacity("old");
    const borrowed = out.unusedCapacitySlice()[0..bytes.len];
    const base = control_bytes + out.capacity;
    for ([_]bool{ false, true }) |use_set| {
        @memcpy(borrowed, bytes);
        const parsed = try Z.NativeDictionary.initFromStandardDictionary(borrowed);
        const entries = [_]Z.NativeDictionary{parsed.dictionary};
        var options: Z.FrameDecodeOptions = if (use_set)
            .{ .dictionary_set = Z.NativeDictionarySet.init(&entries) }
        else
            .{ .dictionary = parsed.dictionary };
        options.max_total_working_memory = base + decoded_len - 1;
        try std.testing.expectError(error.WorkingMemoryLimitExceeded, Z.decodeFrameAppendWithOptions(h.a, &out, joined, options));
        try std.testing.expectEqualStrings("old", out.items);
        try std.testing.expectEqualSlices(u8, bytes, borrowed);
        options.max_total_working_memory = base + decoded_len;
        try std.testing.expectEqual(decoded_len, try Z.decodeFrameAppendWithOptions(h.a, &out, joined, options));
        try std.testing.expectEqualStrings("old" ++ "A" ** 96, out.items[0..99]);
        try std.testing.expectEqualSlices(u8, payload, out.items[99..]);
        out.items.len = 3;
    }
}
