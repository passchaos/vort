//! A copied byte selects the next literal tree, forcing summary history replay.
const std = @import("std");
const h = @import("helpers.zig");
const Writer = @import("../../encoder/bit_writer.zig").Writer;
const command = @import("../../encoder/command_encoding.zig");
const distance = @import("../../encoder/distance.zig");

pub fn encode(comptime B: type, prefix: []const u8, options: B.StoredStreamOptions, distances: []const usize) ![]u8 {
    const stored = try B.encodeStoredStreamWithOptionsAlloc(h.a, prefix, options);
    var wire = std.ArrayList(u8).fromOwnedSlice(stored);
    errdefer wire.deinit(h.a);
    wire.items.len -= 1; // Replace the final empty block after the aligned prefix.
    var writer: Writer = .{ .out = &wire };
    for (distances, 0..) |back, i| try copyAndLiteral(&writer, back, i + 1 == distances.len, options.large_window);
    writer.alignToByte();
    return wire.toOwnedSlice(h.a);
}

fn copyAndLiteral(writer: *Writer, back: usize, final: bool, large_window: bool) !void {
    try writer.writeBits(h.a, @intFromBool(final), 1);
    if (final) try writer.writeBits(h.a, 0, 1); // ISLASTEMPTY.
    try writer.writeBits(h.a, 0, 2);
    try writer.writeBits(h.a, 2, 16); // Three decoded bytes.
    if (!final) try writer.writeBits(h.a, 0, 1); // ISUNCOMPRESSED.
    try writer.writeBits(h.a, 0, 3); // One literal, command and distance block type.
    try writer.writeBits(h.a, 0, 2); // NPOSTFIX.
    try writer.writeBits(h.a, 0, 4); // NDIRECT.
    try writer.writeBits(h.a, 0, 2); // LSB6 context mode.
    try writer.writeBits(h.a, 1, 1);
    try writer.writeBits(h.a, 0, 3); // Two literal trees.
    try writer.writeBits(h.a, 0, 1); // Context-map RLE disabled.
    try writer.writeBits(h.a, 1, 2);
    try writer.writeBits(h.a, 1, 2);
    try writer.writeBits(h.a, 0, 1);
    try writer.writeBits(h.a, 1, 1); // Two-symbol context-map tree.
    for (0..64) |context| try writer.writeBits(h.a, @intFromBool(context == ('b' & 63)), 1);
    try writer.writeBits(h.a, 0, 1); // IMTF disabled.
    try writer.writeBits(h.a, 0, 1); // One distance tree.
    try single(writer, 'd', 8);
    try single(writer, 'c', 8);
    const copied = command.forLengths(0, 2, false).?;
    const tail = command.forLengths(1, 2, true).?;
    try writer.writeBits(h.a, 1, 2);
    try writer.writeBits(h.a, 1, 2);
    try writer.writeBits(h.a, copied.symbol, 10);
    try writer.writeBits(h.a, tail.symbol, 10);
    const dist = distance.encode(back, 0).?;
    try single(writer, dist.symbol, if (large_window) 8 else 6);
    try writer.writeBits(h.a, @intFromBool(copied.symbol > tail.symbol), 1);
    try writer.writeBits(h.a, dist.extra, dist.extra_bits);
    try writer.writeBits(h.a, @intFromBool(tail.symbol > copied.symbol), 1);
}

fn single(writer: *Writer, symbol: u16, bits: u6) !void {
    try writer.writeBits(h.a, 1, 2);
    try writer.writeBits(h.a, 0, 2);
    try writer.writeBits(h.a, symbol, bits);
}

pub fn successiveDistances(comptime B: type) !void {
    const first = 65537;
    const prefix_len = 3 * first;
    const second = first + first / 2;
    const plain = try h.a.alloc(u8, prefix_len + 6);
    defer h.a.free(plain);
    @memset(plain, 'a');
    plain[prefix_len - first + 1] = 'b'; // The first copy yields "ab", then literal tree 1 emits 'c'.
    plain[prefix_len + 3 - second] = 'x'; // The second copy yields "xa", then literal tree 0 emits 'd'.
    @memcpy(plain[prefix_len..], "abcxad");
    const history = try h.a.alloc(u8, second);
    defer h.a.free(history);
    for ([_]u5{ 24, 30 }) |bits| {
        const large = bits > 24;
        const wire = try encode(B, plain[0..prefix_len], .{ .window_bits = bits, .large_window = large }, &.{ first, second });
        defer h.a.free(wire);
        const options: B.DecodeOptions = .{ .allow_large_window = large };
        const oracle = try B.summarizeStreamWithHistoryAndOptions(wire, history, options);
        try std.testing.expectEqual(bits, oracle.window_bits);
        try std.testing.expectEqual(large, oracle.large_window);
        try std.testing.expectEqual(@as(B.Counter, plain.len), oracle.decoded_bytes);
        try std.testing.expectEqual(second, oracle.max_lz77_distance);
        const decoded = try B.decodeStreamAllocExactSizeWithOptions(h.a, wire, plain.len, options);
        defer h.a.free(decoded);
        try std.testing.expectEqualSlices(u8, plain, decoded);

        // Record both real misses, without prescribing the allocating API's
        // growth factor. The first block leaves the final size unknown.
        var diagnostics: B.StreamSummaryDiagnostics = .{};
        try std.testing.expectError(error.UnsupportedBrotliFeature, B.summarizeStreamWithOptionsAndDiagnostics(wire, options, &diagnostics));
        try std.testing.expectEqual(first, diagnostics.suggested_history_bytes);
        try std.testing.expectEqual((@as(usize, 1) << bits) - 16, diagnostics.max_history_bytes);
        try std.testing.expectError(error.UnsupportedBrotliFeature, B.summarizeStreamLimitedWithHistoryAndOptionsAndDiagnostics(wire, history[0 .. first - 1], plain.len, options, &diagnostics));
        try std.testing.expectEqual(first, diagnostics.suggested_history_bytes);
        try std.testing.expectEqual(plain.len, diagnostics.max_history_bytes);
        try std.testing.expectError(error.UnsupportedBrotliFeature, B.summarizeStreamWithHistoryAndOptionsAndDiagnostics(wire, history[0..first], options, &diagnostics));
        try std.testing.expectEqual(second, diagnostics.suggested_history_bytes);
        try std.testing.expectEqual(plain.len, diagnostics.max_history_bytes);

        var fixed = std.heap.FixedBufferAllocator.init(history);
        try std.testing.expectEqualDeep(oracle, try B.summarizeStreamAllocWithOptions(fixed.allocator(), wire, options));
        var bounded = options;
        bounded.max_total_working_memory = second + 4096;
        try std.testing.expectEqualDeep(oracle, try B.summarizeStreamAllocWithOptions(h.a, wire, bounded));
        try std.testing.expectError(error.OutputLimitExceeded, B.summarizeStreamAllocLimitedWithOptionsAndDiagnostics(h.a, wire, plain.len - 1, bounded, &diagnostics));
        try std.testing.expectEqual(B.StreamSummaryErrorPhase.meta_block_header, diagnostics.phase);
        try std.testing.expectEqual(@as(usize, 0), diagnostics.suggested_history_bytes);
    }
}
