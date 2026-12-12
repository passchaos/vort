const std = @import("std");
const core = @import("../../../core.zig");
const Sink = @import("../../../io/sink.zig").Sink;
const SliceSource = @import("../../../io/source.zig").SliceSource;
const control_bytes = @import("../encoder/resource_budget.zig").control_bytes;
const t = std.testing;

const window = 32 * 1024;
const first_plain = "abc";
const injected = "DEFGHIJKLMNOPQRSTUVWXYZ0123456789";
const next_plain = "bc" ++ injected;

pub fn contracts(comptime D: type) !void {
    inline for (.{ D.RawDeflateIncrementalFixedEncoder, D.RawDeflateIncrementalBestEncoder }) |Encoder| {
        try blockBoundary(D, Encoder);
        try automaticBoundary(D, Encoder);
        try windowAndReset(Encoder);
        try failedGrowth(D, Encoder);
    }
    try paramsBoundary(D);
    try sourceBoundary(D);
}

fn appendWithoutProgress(encoder: anytype, bytes: []const u8, expected_error: ?anyerror) !void {
    const before = encoder.snapshot();
    if (expected_error) |err| {
        try t.expectError(err, encoder.appendDictionary(bytes));
    } else {
        try encoder.appendDictionary(bytes);
    }
    try t.expectEqualDeep(before, encoder.snapshot());
}

fn expectHistory(encoder: anytype, expected: []const u8, scratch: []u8) !void {
    try t.expectEqual(expected.len, encoder.retainedHistoryLen());
    try t.expectEqualSlices(u8, expected, try encoder.copyHistory(scratch));
}

fn feedBuffered(encoder: anytype, input: []const u8) !void {
    const result = try encoder.step(input, &.{});
    try t.expectEqual(.need_input, result.status);
    try t.expectEqual(input.len, result.progress.input_read);
    try t.expectEqual(@as(usize, 0), result.progress.output_written);
}

fn drain(encoder: anytype, wire: []u8, status: core.StepResult.Status) !usize {
    const result = try encoder.step("", wire);
    try t.expectEqual(status, result.status);
    try t.expectEqual(@as(usize, 0), result.progress.input_read);
    return result.progress.output_written;
}

fn blockBoundary(comptime D: type, comptime Encoder: type) !void {
    var encoder = Encoder.initExactSize(t.allocator, .{
        .block_len = 128,
        .compression = try D.optionsForZlibLevel(1),
    }, first_plain.len + next_plain.len);
    defer encoder.deinit();
    var wire: [128]u8 = undefined;
    var snapshot: [128]u8 = undefined;

    encoder.blockFlush();
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    try t.expectEqual(@as(usize, 0), try drain(&encoder, &wire, .need_input));

    try feedBuffered(&encoder, first_plain);
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    try appendWithoutProgress(&encoder, "", null);
    encoder.blockFlush();
    try t.expectEqual(@as(usize, 0), try drain(&encoder, &.{}, .need_output));
    try t.expect(encoder.pendingOutputLen() > 0);
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    const pending = try encoder.takeOutput(0);
    const boundary = pending.len;
    @memcpy(wire[0..boundary], pending);
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    try t.expectEqual(@as(usize, 0), try drain(&encoder, &.{}, .need_input));
    try t.expect(encoder.snapshot().pending_bits != 0);
    try t.expect(encoder.matchFinderSnapshot().initialized);
    try appendWithoutProgress(&encoder, injected, null);
    try expectHistory(&encoder, first_plain ++ injected, &snapshot);

    try feedBuffered(&encoder, next_plain);
    encoder.finish();
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    const tail = try drain(&encoder, wire[boundary..], .done);
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    try appendWithoutProgress(&encoder, "", null);
    try t.expectEqual(@as(core.StreamCount, first_plain.len + next_plain.len), encoder.snapshot().input_read);
    try t.expectEqual(@as(core.StreamCount, boundary + tail), encoder.snapshot().output_written);
    try expectCrossingMatch(D, wire[0 .. boundary + tail]);
}

fn automaticBoundary(comptime D: type, comptime Encoder: type) !void {
    var encoder = Encoder.initWithOptions(t.allocator, .{
        .block_len = first_plain.len,
        .compression = try D.optionsForZlibLevel(1),
    });
    defer encoder.deinit();
    const result = try encoder.step(first_plain ++ "X", &.{});
    try t.expectEqual(.need_output, result.status);
    try t.expectEqual(first_plain.len, result.progress.input_read);
    const paused = encoder.snapshot();
    try t.expectEqual(@as(usize, 0), paused.buffered_input);
    try t.expect(!paused.flushing);
    const matcher = encoder.matchFinderSnapshot();
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    try t.expectEqual(matcher, encoder.matchFinderSnapshot());
    try t.expect((try encoder.takeOutput(0)).len > 0);
    try appendWithoutProgress(&encoder, injected, null);
    var scratch: [128]u8 = undefined;
    try expectHistory(&encoder, first_plain ++ injected, &scratch);
}

fn expectCrossingMatch(comptime D: type, wire: []const u8) !void {
    const Decoder = D.RawDeflateIncrementalFixedLiteralDecoder;
    const expected = first_plain ++ next_plain;
    var history: [Decoder.required_history_len]u8 = undefined;
    var decoder = try Decoder.initWithHistory(.{ .expected_output_len = expected.len }, &history);
    var output: [expected.len + 1]u8 = undefined;

    for ([_]enum { append, replace, unchanged }{ .append, .replace, .unchanged }) |mode| {
        decoder.reset();
        const first = try decoder.stepToBlockBoundary(wire, &output);
        try t.expect(first.block_boundary);
        const at = decoder.blockBoundaryPosition() orelse return error.TestUnexpectedResult;
        try t.expect(at.compressed_bit_offset != 0);
        try t.expectEqual(first_plain.len, first.progress.output_written);
        try t.expectEqualSlices(u8, first_plain, output[0..first_plain.len]);
        const tail = wire[first.progress.input_read..];

        switch (mode) {
            .append => try decoder.appendDictionary(injected),
            .replace => try decoder.seedDictionary(injected),
            .unchanged => {},
        }
        // If this block copied only injected bytes, replacing the history
        // would suffice. The match must start in the previous plaintext.
        if (mode != .append) {
            try t.expectError(error.InvalidMatch, decoder.step(tail, output[first_plain.len..]));
            continue;
        }
        const final = try decoder.step(tail, output[first_plain.len..]);
        try t.expectEqual(.done, final.status);
        try t.expectEqual(tail.len, final.progress.input_read);
        try t.expectEqual(next_plain.len, final.progress.output_written);
        try t.expectEqualSlices(u8, expected, output[0..expected.len]);
        try decoder.finish();
    }
}

fn windowAndReset(comptime Encoder: type) !void {
    const preset = try t.allocator.alloc(u8, window - 5);
    defer t.allocator.free(preset);
    for (preset, 0..) |*byte, i| byte.* = @truncate(i ^ (i >> 8));
    const scratch = try t.allocator.alloc(u8, window);
    defer t.allocator.free(scratch);
    var encoder = Encoder.initWithDictionary(t.allocator, .{}, preset);
    defer encoder.deinit();

    const appended = "hello world";
    var caller_bytes = appended.*;
    try appendWithoutProgress(&encoder, &caller_bytes, null);
    @memset(&caller_bytes, 0x71);
    try t.expectEqual(window, encoder.retainedHistoryLen());
    const saved = try encoder.copyHistory(scratch);
    const eviction = appended.len - (window - preset.len);
    try t.expectEqualSlices(u8, preset[eviction..], saved[0 .. window - appended.len]);
    try t.expectEqualSlices(u8, appended, saved[window - appended.len ..]);

    const matcher = encoder.matchFinderSnapshot();
    try appendWithoutProgress(&encoder, encoder.history.items[0..1], error.InvalidBlockPlan);
    try appendWithoutProgress(&encoder, std.mem.asBytes(&encoder)[0..1], error.InvalidBlockPlan);
    try t.expectEqual(matcher, encoder.matchFinderSnapshot());
    try t.expectEqualSlices(u8, preset[eviction..], (try encoder.copyHistory(scratch))[0 .. window - appended.len]);
    try t.expectEqualSlices(u8, appended, scratch[window - appended.len ..]);

    const oversized = try t.allocator.alloc(u8, window + 9);
    defer t.allocator.free(oversized);
    for (oversized, 0..) |*byte, i| byte.* = @truncate((i * 31) ^ (i >> 8));
    try appendWithoutProgress(&encoder, oversized, null);
    try expectHistory(&encoder, oversized[oversized.len - window ..], scratch);
    encoder.resetKeepHistory();
    try expectHistory(&encoder, oversized[oversized.len - window ..], scratch);

    encoder.fullFlush();
    var marker: [16]u8 = undefined;
    try t.expect((try drain(&encoder, &marker, .need_input)) > 0);
    try expectHistory(&encoder, "", scratch);
    try appendWithoutProgress(&encoder, appended, null);
    try expectHistory(&encoder, appended, scratch);
    encoder.reset();
    try expectHistory(&encoder, preset, scratch);
}

fn failedGrowth(comptime D: type, comptime Encoder: type) !void {
    const preset = "preset";
    var denied = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var encoder = Encoder.initWithDictionary(denied.allocator(), .{}, preset);
    defer encoder.deinit();
    var scratch: [64]u8 = undefined;
    try appendWithoutProgress(&encoder, "", null);
    try t.expect(!denied.has_induced_failure);
    try appendWithoutProgress(&encoder, injected, error.OutOfMemory);
    try expectHistory(&encoder, preset, &scratch);
    denied.fail_index = std.math.maxInt(usize);
    try appendWithoutProgress(&encoder, injected, null);
    try expectHistory(&encoder, preset ++ injected, &scratch);

    var profile: D.EncodeMemoryProfile = .{};
    {
        var capped = Encoder.initWithDictionary(t.allocator, .{}, preset);
        defer capped.deinit();
        capped.options.compression.max_total_working_memory = control_bytes;
        capped.options.compression.memory_profile = &profile;
        const profile_before = profile;
        try appendWithoutProgress(&capped, std.mem.asBytes(&profile), error.InvalidBlockPlan);
        try t.expectEqualDeep(profile_before, profile);
        try appendWithoutProgress(&capped, injected, error.WorkingMemoryLimitExceeded);
        try t.expect(capped.memorySnapshot().hit_limit);
        try expectHistory(&capped, preset, &scratch);
        capped.options.compression.max_total_working_memory = null;
        try appendWithoutProgress(&capped, injected, null);
        try expectHistory(&capped, preset ++ injected, &scratch);
    }
    try t.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

fn paramsBoundary(comptime D: type) !void {
    var encoder = D.RawDeflateIncrementalBestEncoder.init(t.allocator);
    defer encoder.deinit();
    var wire: [128]u8 = undefined;
    try feedBuffered(&encoder, first_plain);
    encoder.blockFlush();
    _ = try drain(&encoder, &wire, .need_input);
    try encoder.requestParams(.{ .level = 0 });
    try t.expect(encoder.snapshot().params_boundary_pending);
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);
    _ = try drain(&encoder, &wire, .need_input);
    try appendWithoutProgress(&encoder, injected, null);
    var snapshot: [128]u8 = undefined;
    try expectHistory(&encoder, first_plain ++ injected, &snapshot);
}

const PausingSink = struct {
    bytes: [128]u8 = undefined,
    position: usize = 0,
    writes: usize = 0,
    fail: bool = false,

    fn sink(self: *PausingSink) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *PausingSink = @ptrCast(@alignCast(context));
        self.writes += 1;
        if (self.fail or offset != self.position or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        @memcpy(self.bytes[self.position..][0..bytes.len], bytes);
        self.position += bytes.len;
        return bytes.len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {}
};

fn sourceBoundary(comptime D: type) !void {
    var scratch: [13]u8 = undefined;
    var input = SliceSource{ .bytes = first_plain ++ next_plain };
    const source = input.source();
    var output: PausingSink = .{};
    const sink = output.sink();
    var encoder = try D.RawDeflateSourceEncoder.init(t.allocator, .{
        .encode = .{ .block_len = 128, .compression = try D.optionsForZlibLevel(1) },
        .expected_input_len = input.bytes.len,
    }, &scratch);
    defer encoder.deinit();
    try encoder.writeSource(source, .{ .len = first_plain.len }, sink);
    try appendWithoutProgress(&encoder, injected, error.InvalidEncoderState);

    output.fail = true;
    try t.expectError(error.SinkWriteFailed, encoder.flushWithMode(.block, sink));
    try t.expect(encoder.snapshot().pending_output > 0);
    try appendWithoutProgress(&encoder, injected, error.InvalidStreamState);
    try appendWithoutProgress(&encoder, "", null);
    try t.expectEqual(@as(usize, 1), output.writes);
    output.fail = false;
    try encoder.flushWithMode(.block, sink);
    const boundary_bytes = output.position;
    const boundary_bits = encoder.encoder.snapshot().pending_bits;
    try t.expect(boundary_bits != 0);

    const writes = output.writes;
    try appendWithoutProgress(&encoder, injected, null);
    try t.expectEqual(writes, output.writes);
    try encoder.writeSource(source, .{ .offset = first_plain.len, .len = next_plain.len }, sink);
    const result = try encoder.finish(sink);
    try t.expectEqual(@as(u64, input.bytes.len), result.input_read);
    try t.expectEqual(@as(u64, output.position), result.output_written);
    try appendWithoutProgress(&encoder, injected, error.InvalidStreamState);
    try expectCrossingMatch(D, output.bytes[0..output.position]);

    const Decoder = D.RawDeflateSourceDecoder;
    var history: [window]u8 = undefined;
    var compressed_scratch: [7]u8 = undefined;
    var decoder = try Decoder.init(.{ .expected_output_len = input.bytes.len }, &history, &compressed_scratch);
    var compressed = SliceSource{ .bytes = output.bytes[0..output.position] };
    var decoded: PausingSink = .{};
    const boundary = try decoder.pumpToBlockBoundary(compressed.source(), decoded.sink());
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = .{
        .compressed_byte_offset = boundary_bytes,
        .compressed_bit_offset = boundary_bits,
        .decoded_offset = first_plain.len,
    } }, boundary);
    try t.expectEqualSlices(u8, first_plain, decoded.bytes[0..decoded.position]);
    try appendWithoutProgress(&decoder, injected, null);
    const finished = try decoder.pump(compressed.source(), decoded.sink());
    try t.expectEqual(@as(u64, output.position), finished.input_read);
    try t.expectEqual(@as(u64, input.bytes.len), finished.output_written);
    try t.expectEqualSlices(u8, input.bytes, decoded.bytes[0..decoded.position]);
}
