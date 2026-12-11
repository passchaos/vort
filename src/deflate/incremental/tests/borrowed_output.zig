const std = @import("std");
const BitWriter = @import("../../../bitstream.zig").BitWriter;
const deflate = @import("../../../deflate.zig");
const deflate64 = @import("../../../deflate64.zig");
const fixtures = @import("rolling_semantic/fixtures.zig");

const allocator = std.testing.allocator;
const Raw = deflate.RawDeflateIncrementalFixedLiteralDecoder;
const stored = [_]u8{ 1, 3, 0, 0xfc, 0xff, 'a', 'b', 'c' };

fn writeStored(writer: *BitWriter, payload: []const u8) !void {
    try writer.writeBits(allocator, 0, 3);
    try writer.alignToByte(allocator);
    const len: u16 = @intCast(payload.len);
    try writer.writeBits(allocator, len, 16);
    try writer.writeBits(allocator, ~len, 16);
    try writer.bytes.appendSlice(allocator, payload);
}

fn checkBorrowed(decoder: anytype, wire: []const u8, expected: []const u8, input_chunk: usize, limit: usize) !void {
    var read: usize = 0;
    var written: usize = 0;
    while (true) {
        const start = decoder.history_pos;
        const result = try decoder.stepBorrowed(wire[read..][0..@min(input_chunk, wire.len - read)], limit);
        try std.testing.expectEqual(result.progress.output_written, result.output.len);
        try std.testing.expect(result.output.len <= @min(limit, decoder.history.len - start));
        if (result.output.len != 0)
            try std.testing.expect(result.output.ptr == decoder.history[start..].ptr);
        try std.testing.expectEqualSlices(u8, expected[written..][0..result.output.len], result.output);
        written += result.output.len;
        read += result.progress.input_read;
        if (result.status == .done) break;
        try std.testing.expect(result.progress.input_read != 0 or result.output.len != 0);
    }
    try std.testing.expectEqual(wire.len, read);
    try std.testing.expectEqual(expected.len, written);
    try decoder.finish();
}

fn checkWindow(comptime Decoder: type) !void {
    const window = Decoder.required_history_len;
    const prelude_len = 2 * window - 7;
    const expected = try allocator.alloc(u8, prelude_len + 9 + "mid".len + 9 + 9);
    defer allocator.free(expected);
    for (expected[0..prelude_len], 0..) |*byte, index|
        byte.* = @truncate((index *% 73) ^ (index >> 8) ^ (index >> 12));

    var writer: BitWriter = .{};
    defer writer.deinit(allocator);
    var prelude: []const u8 = expected[0..prelude_len];
    while (prelude.len != 0) {
        const n = @min(prelude.len, 32768);
        try writeStored(&writer, prelude[0..n]);
        prelude = prelude[n..];
    }
    const distance_symbol: u5 = if (window == 32768) 29 else 31;
    const distance_bits: u6 = if (window == 32768) 13 else 14;
    const max_distance_extra = (@as(usize, 1) << @intCast(distance_bits)) - 1;
    const len_nine = @bitReverse(@as(u7, 263 - 256));

    // Start seven bytes before the ring end. The old source starts one byte
    // later, overlaps the destination, and wraps before that destination does.
    try writer.writeBits(allocator, 2, 3);
    try writer.writeBits(allocator, len_nine, 7);
    try writer.writeBits(allocator, @bitReverse(distance_symbol), 5);
    try writer.writeBits(allocator, max_distance_extra - 1, distance_bits);
    try writer.writeBits(allocator, 0, 7);
    for (prelude_len..prelude_len + 9) |index| expected[index] = expected[index - (window - 1)];

    try writeStored(&writer, "mid");
    @memcpy(expected[prelude_len + 9 ..][0..3], "mid");

    // The final block reads and writes the same slots at exactly one window's
    // distance, then uses the new output for a distance-one recurrence.
    try writer.writeBits(allocator, 3, 3);
    try writer.writeBits(allocator, len_nine, 7);
    try writer.writeBits(allocator, @bitReverse(distance_symbol), 5);
    try writer.writeBits(allocator, max_distance_extra, distance_bits);
    try writer.writeBits(allocator, len_nine, 7);
    try writer.writeBits(allocator, 0, 5);
    try writer.writeBits(allocator, 0, 7);
    const final_match = prelude_len + 9 + "mid".len;
    for (final_match..final_match + 9) |index| expected[index] = expected[index - window];
    @memset(expected[final_match + 9 ..], expected[final_match + 8]);

    const wire = try writer.toOwnedSlice(allocator);
    defer allocator.free(wire);
    const history = try allocator.alloc(u8, window);
    defer allocator.free(history);
    var decoder = try Decoder.initWithHistory(.{ .expected_output_len = expected.len }, history);
    try checkBorrowed(&decoder, wire, expected, wire.len, std.math.maxInt(usize));
    decoder.resetKeepHistory();
    decoder.options.track_symbol_positions = true;
    try checkBorrowed(&decoder, wire, expected, 1, 13);
    try std.testing.expectEqual(window, decoder.retainedHistoryLen());
    const chronological = try allocator.alloc(u8, window);
    defer allocator.free(chronological);
    try std.testing.expectEqualSlices(u8, expected[expected.len - window ..], try decoder.copyHistory(chronological));
}

test "Deflate borrowed output copies overlapping old history across wrap at 32 and 64 KiB" {
    try checkWindow(Raw);
    try checkWindow(deflate64.IncrementalDecoder);
}

test "Deflate borrowed output enforces output limits and preflights aliases" {
    inline for (.{ Raw, deflate64.IncrementalDecoder }) |Decoder| {
        var no_history = Decoder.init();
        const untouched = no_history.diagnostics();
        try std.testing.expectError(error.OutputTooSmall, no_history.stepBorrowed(&stored, 0));
        try std.testing.expectEqualDeep(untouched, no_history.diagnostics());

        var history: [Decoder.required_history_len]u8 = @splat(0x5a);
        var decoder = try Decoder.initWithHistory(.{ .expected_output_len = 2 }, &history);
        const before = decoder.diagnostics();
        try std.testing.expectError(error.InvalidBlockPlan, decoder.stepBorrowed(history[1..2], 0));
        try std.testing.expectError(error.InvalidBlockPlan, decoder.stepBorrowed(std.mem.asBytes(&decoder)[0..1], history.len));
        try std.testing.expectEqualDeep(before, decoder.diagnostics());
        try std.testing.expect(std.mem.allEqual(u8, &history, 0x5a));

        var overlapping: struct { decoder: Decoder, extra: [Decoder.required_history_len]u8 } = undefined;
        overlapping.decoder = try Decoder.initWithHistory(.{}, std.mem.asBytes(&overlapping)[0..history.len]);
        try std.testing.expectError(error.InvalidBlockPlan, overlapping.decoder.stepBorrowed(&stored, 0));

        try std.testing.expectError(error.SizeMismatch, decoder.stepBorrowed(&stored, history.len));
        decoder.resetKeepHistoryWithOptions(.{ .max_output_len = 2 });
        try std.testing.expectError(error.OutputLimitExceeded, decoder.stepBorrowed(&stored, history.len));
        decoder.resetKeepHistoryWithOptions(.{ .max_output_len = 1, .stop_at_output_limit = true });
        const poll = try decoder.stepBorrowed(&stored, 0);
        try std.testing.expectEqual(.need_output, poll.status);
        try std.testing.expectEqual(@as(usize, 0), poll.output.len);
        const first = try decoder.stepBorrowed(stored[poll.progress.input_read..], history.len);
        try std.testing.expectEqual(.need_output, first.status);
        try std.testing.expectEqualStrings("a", first.output);
        const suffix = stored[poll.progress.input_read + first.progress.input_read ..];
        const blocked = try decoder.stepBorrowed(suffix, history.len);
        try std.testing.expectEqual(.need_output, blocked.status);
        try std.testing.expectEqual(@as(usize, 0), blocked.progress.input_read);
        try std.testing.expectEqual(@as(usize, 0), blocked.output.len);
        decoder.options.max_output_len = 4;
        try checkBorrowed(&decoder, suffix, "bc", suffix.len, history.len);
    }
}

test "Deflate borrowed output disables semantic admission and resumes after an explicit drain" {
    const fixture = try fixtures.capacityRegression(allocator);
    defer fixture.deinit(allocator);
    const wire = fixture.encoded[0..fixture.body_len];
    var history: [Raw.recommended_history_len]u8 = undefined;
    var workspace: Raw.SemanticWorkspace = undefined;
    var decoder = try Raw.initWithHistory(.{ .expected_output_len = fixture.payload.len }, &history);
    try decoder.attachSemanticWorkspace(&workspace);
    try checkBorrowed(&decoder, wire, fixture.payload, wire.len, history.len);
    try std.testing.expectEqual(@as(u64, 0), decoder.semanticBlocksStarted());

    decoder.resetKeepHistory();
    const first = try decoder.step(wire, &.{});
    try std.testing.expectEqual(Raw.Phase.fast_dynamic_block, decoder.phase);
    const before = decoder.diagnostics();
    const rest = wire[first.progress.input_read..];
    try std.testing.expectError(error.InvalidStreamState, decoder.stepBorrowed(rest, history.len));
    try std.testing.expectEqualDeep(before, decoder.diagnostics());
    const copied = try allocator.alloc(u8, fixture.payload.len);
    defer allocator.free(copied);
    const drained = try decoder.drainSemanticToCompact(copied);
    try std.testing.expectEqual(.need_input, drained.status);
    try std.testing.expectEqual(@as(usize, 0), drained.progress.input_read);
    const prefix_len = drained.progress.output_written;
    try std.testing.expectEqualSlices(u8, fixture.payload[0..prefix_len], copied[0..prefix_len]);
    try checkBorrowed(&decoder, rest, fixture.payload[prefix_len..], rest.len, history.len);
}
