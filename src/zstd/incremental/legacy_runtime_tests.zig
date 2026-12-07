const std = @import("std");
const legacy = @import("../legacy/decoder.zig");
const support = @import("../legacy/test_support.zig");

const unknown_header = [_]u8{ 0x27, 0xb5, 0x2f, 0xfd, 0, 0 };
const raw_block = [_]u8{ 0x40, 0, 3, 'a', 'b', 'c' };
const end = [_]u8{ 0xc0, 0, 0 };
const wire = unknown_header ++ raw_block ++ end;

pub fn defaults(comptime Z: type) !void {
    var output: [16]u8 = @splat(0xa5);
    try std.testing.expectEqual(@as(usize, 3), try Z.decodeFrameInto(&wire, &output));
    try std.testing.expectEqualStrings("abc", output[0..3]);
    var decoder = Z.IncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .stop_after_first_frame = true });
    defer decoder.deinit();
    const result = try decoder.step(&wire, &output);
    try std.testing.expectEqual(@as(usize, wire.len), result.progress.input_read);
    try std.testing.expectEqual(@as(usize, 3), result.progress.output_written);
    try std.testing.expectEqualStrings("abc", output[0..3]);
    try decoder.finish();

    // Wide metadata is valid independently of one addressable output slice.
    var header = [_]u8{ 0x27, 0xb5, 0x2f, 0xfd, 0xe0 } ++ [_]u8{0} ** 8;
    std.mem.writeInt(u64, header[5..13], (@as(u64, 1) << 32) + 3, .little);
    const parsed = try legacy.frameHeaderOf(.v07, &header);
    try std.testing.expectEqual((@as(u64, 1) << 32) + 3, parsed.window_size.?);

    // The largest header combines a window, four dictionary-ID bytes and
    // eight content-size bytes. Every split must fit the driver header.
    var long_header = [_]u8{ 0x27, 0xb5, 0x2f, 0xfd, 0xc3, 0, 0, 0, 0, 0 } ++ [_]u8{0} ** 8;
    std.mem.writeInt(u64, long_header[10..18], 3, .little);
    const long_wire = long_header ++ raw_block ++ end;
    for (0..long_header.len + 1) |cut| {
        decoder.reset();
        const prefix = try decoder.step(long_wire[0..cut], &output);
        const suffix = try decoder.step(long_wire[cut..], output[prefix.progress.output_written..]);
        try std.testing.expectEqual(@as(usize, 3), prefix.progress.output_written + suffix.progress.output_written);
        try std.testing.expectEqualStrings("abc", output[0..3]);
        try decoder.finish();
    }
}

pub fn wideCounts(comptime Z: type) !void {
    const boundary: u64 = @as(u64, 1) << 32;
    var header = [_]u8{ 0x27, 0xb5, 0x2f, 0xfd, 0xc0, 0 } ++ [_]u8{0} ** 8;
    std.mem.writeInt(u64, header[6..14], boundary + 3, .little);
    var decoder = Z.IncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{
        .stop_after_first_frame = true,
        .max_output_len = boundary + 3,
        .max_decoded_buffer_len = boundary + 3,
        .expected_output_len = boundary + 3,
    });
    defer decoder.deinit();
    _ = try decoder.step(&header, &.{});
    try std.testing.expectEqual(boundary + 3, decoder.snapshot().decoded_len.?);
    // Seed logical counters at the boundary without allocating four GiB.
    decoder.output_written = boundary - 1;
    decoder.legacy_produced = boundary - 1;
    decoder.legacy.?.v07.produced = boundary - 1;
    var output: [8]u8 = @splat(0xa5);
    const tail = [_]u8{ 0x40, 0, 4, 'a', 'b', 'c', 'd' } ++ end;
    const result = try decoder.step(&tail, &output);
    try std.testing.expectEqual(@as(usize, 4), result.progress.output_written);
    try std.testing.expectEqualStrings("abcd", output[0..4]);
    try std.testing.expectEqual(boundary + 3, decoder.snapshot().output_written);
    try std.testing.expect(std.mem.allEqual(u8, output[4..], 0xa5));
    try decoder.finish();
}

pub fn pendingAndFailure(comptime Z: type) !void {
    const repeated = unknown_header ++ [_]u8{ 0x80, 0, 3, 'x' };
    var decoder = Z.IncrementalFrameDecoder.init(std.testing.allocator);
    defer decoder.deinit();
    _ = try decoder.step(&repeated, &.{});
    const blocked = try decoder.step(&.{}, &.{});
    try std.testing.expectEqual(.need_output, blocked.status);
    try std.testing.expectError(error.OutputTooSmall, decoder.finish());
    var output: [16]u8 = @splat(0xa5);
    const drained = try decoder.step(&end, &output);
    try std.testing.expectEqual(@as(usize, 3), drained.progress.output_written);
    try std.testing.expectEqualStrings("xxx", output[0..3]);
    try decoder.finish();

    decoder.reset();
    const corrupt = unknown_header ++ raw_block ++ [_]u8{ 0x42, 0, 1 };
    try std.testing.expectError(error.CorruptFrame, decoder.step(&corrupt, &output));
    try std.testing.expectEqualStrings("abc", output[0..3]);
    try std.testing.expectEqual(@as(u64, 3), decoder.snapshot().output_written);
    try std.testing.expectEqual(@as(usize, 3), decoder.snapshot().last_step_progress.output_written);

    // A compressed block starts at the complete raw/RLE output position.
    const fixture = try support.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer std.testing.allocator.free(fixture);
    const frame_header = try legacy.frameHeaderOf(.v07, fixture);
    const joined = try std.mem.concat(std.testing.allocator, u8, &.{ &unknown_header, &raw_block, fixture[frame_header.size..] });
    defer std.testing.allocator.free(joined);
    var with_prefix = Z.IncrementalFrameDecoder.init(std.testing.allocator);
    defer with_prefix.deinit();
    var prefix: [3]u8 = undefined;
    const first = try with_prefix.step(joined, &prefix);
    try std.testing.expectEqual(@as(usize, 3), first.progress.output_written);
    try std.testing.expectEqual(@as(u64, 3), with_prefix.legacy.?.v07.decoder.committed);
    var remaining: [100]u8 = undefined;
    _ = try with_prefix.step(&.{}, &remaining);
    try with_prefix.finish();
    try support.expectHash(0xde13bd17aca1efa4, &remaining);
}

pub fn allocationFailures(comptime Z: type) !void {
    const Runner = struct {
        fn run(a: std.mem.Allocator, dictionary: bool) !void {
            var decoder = if (dictionary)
                Z.IncrementalFrameDecoder.initWithDictionaryAndOptions(a, Z.NativeDictionary.initRawContent("dictionary history"), .{})
            else
                Z.IncrementalFrameDecoder.init(a);
            defer decoder.deinit();
            var output: [16]u8 = undefined;
            _ = try decoder.step(&wire, &output);
            try decoder.finish();
            try std.testing.expectEqualStrings("abc", output[0..3]);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Runner.run, .{false});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Runner.run, .{true});

    const compressed = try support.decodeHex("legacy-v07-long-match.frame.hex");
    defer std.testing.allocator.free(compressed);
    var limited = Z.IncrementalFrameDecoder.initWithOptions(std.testing.allocator, .{ .max_block_size = 1024 });
    defer limited.deinit();
    var output: [1024]u8 = @splat(0xa5);
    try std.testing.expectError(error.OutputLimitExceeded, limited.step(compressed, &output));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
}

pub fn dictionaryAliases(comptime Z: type) !void {
    const bytes = try support.decodeHex("legacy-v07-dictionary.zdict.hex");
    defer std.testing.allocator.free(bytes);
    const dictionary = try Z.NativeDictionary.initFromLegacyDictionary(bytes);
    // Only entropy metadata overlaps; the content slice itself is disjoint.
    var decoder = Z.IncrementalFrameDecoder.initWithDictionaryAndOptions(std.testing.allocator, dictionary, .{});
    defer decoder.deinit();
    try std.testing.expectError(error.InvalidBlockPlan, decoder.bindStableOutput(bytes[0..8]));
    const history = try @import("../decode/history_workspace.zig").Binding.init(bytes[0..8]);
    try std.testing.expectError(error.InvalidBlockPlan, history.validateDictionary(dictionary));
    const compressed_workspace = @import("../decode/compressed_workspace.zig");
    const compressed = try compressed_workspace.Binding.initForWindow(bytes[0..compressed_workspace.requiredLenForWindow(0)], 0);
    try std.testing.expectError(error.InvalidBlockPlan, compressed.validateDictionary(dictionary));
    try std.testing.expectError(error.InvalidBlockPlan, @import("../source/output_alias.zig").validateOptions(bytes[0..8], .{
        .dictionary = @as(?Z.NativeDictionary, dictionary),
        .dictionary_set = @as(?Z.NativeDictionarySet, null),
    }));
}
