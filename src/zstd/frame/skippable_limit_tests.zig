//! Cumulative skippable admission on the buffered decode entry points.
const std = @import("std");
const core = @import("../../core.zig");
const t = std.testing;
const sentinel = 0xa5;
const pre = "\x28\xb5\x2f\xfd\x20\x03\x19\x00\x00pre";
const post = "\x28\xb5\x2f\xfd\x20\x04\x21\x00\x00post";
const skip = "\x50\x2a\x4d\x18\x03\x00\x00\x00abc";
const empty_skip = "\x51\x2a\x4d\x18\x00\x00\x00\x00";
const wire = pre ++ skip ++ empty_skip ++ skip ++ post;
const plain = "prepost";

pub fn contracts(comptime Z: type) !void {
    const tight: Z.FrameDecodeOptions = .{ .max_skippable_bytes = 5 };
    const exact: Z.FrameDecodeOptions = .{ .max_skippable_bytes = 6 };
    var output: [plain.len + 1]u8 = @splat(sentinel);
    var heap = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0, .resize_fail_index = 0 });
    var output_list: std.ArrayList(u8) = .empty;
    defer output_list.deinit(t.allocator);
    try output_list.ensureTotalCapacityPrecise(t.allocator, plain.len + 4);
    output_list.appendSliceAssumeCapacity("old");
    @memset(output_list.unusedCapacitySlice(), sentinel);
    try t.expectError(error.OutputLimitExceeded, Z.decodedFrameSizeWithOptions(wire, tight));
    try t.expectError(error.OutputLimitExceeded, Z.decodeFrameIntoWithOptions(heap.allocator(), wire, &output, tight));
    try t.expectError(error.OutputLimitExceeded, Z.decodeFrameAllocWithOptions(heap.allocator(), wire, tight));
    try t.expectError(error.OutputLimitExceeded, Z.decodeFrameAppendWithOptions(heap.allocator(), &output_list, wire, tight));
    try t.expect(!heap.has_induced_failure);
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    try t.expectEqualStrings("old", output_list.items);
    try t.expect(std.mem.allEqual(u8, output_list.unusedCapacitySlice(), sentinel));

    var chunks: [2 * wire.len][]const u8 = @splat("");
    for (0..wire.len) |index| chunks[2 * index] = wire[index..][0..1];
    var scratch: [wire.len]u8 = @splat(sentinel);
    try t.expectError(error.OutputLimitExceeded, Z.decodedFrameChunksSizeWithOptions(&chunks, &scratch, tight));
    try t.expectError(error.OutputLimitExceeded, Z.decodeFrameChunksIntoWithOptions(heap.allocator(), &chunks, &scratch, &output, tight));
    try t.expect(std.mem.allEqual(u8, &scratch, sentinel));
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    try t.expectEqual(plain.len, try Z.decodeFrameChunksIntoWithOptions(t.allocator, &chunks, &scratch, &output, exact));
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqual(@as(u8, sentinel), output[plain.len]);

    var reusable = Z.NativeFrameDecoder.initWithOptions(t.allocator, tight);
    defer reusable.deinit();
    const retained = try reusable.decodeScratch(pre);
    try t.expectError(error.OutputLimitExceeded, reusable.decodeScratch(wire));
    try t.expectError(error.OutputLimitExceeded, reusable.decodedSize(wire));
    try t.expectEqualStrings("pre", retained);
    try t.expectEqual(plain.len, try reusable.decodeIntoSliceWithOptions(wire, &output, exact));
    try t.expectEqualStrings(plain, output[0..plain.len]);

    try t.expectEqual(@as(core.StreamCount, plain.len), try Z.decodedFrameSizeWithOptions(wire, exact));
    try t.expectEqual(@as(core.StreamCount, 0), try Z.decodedFrameSizeWithOptions(empty_skip, .{ .max_skippable_bytes = 0 }));
    try t.expectEqual(@as(core.StreamCount, 3), try Z.decodedFrameSizeWithOptions(pre[4..], .{
        .format = .magicless,
        .max_skippable_bytes = 0,
    }));

    // A complete header can refuse the declaration before testing its body.
    try t.expectError(error.OutputLimitExceeded, Z.decodedFrameSizeWithOptions(skip[0..8], .{ .max_skippable_bytes = 2 }));
    try t.expectError(error.TruncatedFrame, Z.decodedFrameSizeWithOptions(skip[0..8], .{ .max_skippable_bytes = 3 }));
    try t.expectError(error.TruncatedFrame, Z.decodedFrameSizeWithOptions(skip[0..7], .{ .max_skippable_bytes = 0 }));
}
