const std = @import("std");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const DecodeResult = @import("../../io/decode_source.zig").Result;

const input_base: u64 = (1 << 63) - 83;
const wire_base: u64 = (1 << 63) + 131;
const output_base: u64 = (1 << 63) + 571;
const history_len = 383;
const preset_len = 137;
const first_len = history_len - preset_len;
const next_len = 193;

const Input = struct {
    base: u64,
    bytes: []const u8,
    allowed_end: ?usize = null,
    calls: usize = 0,
    last_offset: u64 = 0,
    last_size: usize = 0,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = self.base + self.bytes.len, .read_at = readAt };
    }

    fn readAt(context: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.last_offset = offset;
        self.last_size = destination.len;
        const end = self.allowed_end orelse self.bytes.len;
        if (offset < self.base or offset - self.base > end) return error.SourceReadFailed;
        const start: usize = @intCast(offset - self.base);
        if (destination.len == 0 or destination.len > end - start) return error.SourceReadFailed;
        @memcpy(destination, self.bytes[start..][0..destination.len]);
        return destination.len;
    }
};

const Output = struct {
    base: u64,
    bytes: []u8,
    position: usize = 0,
    calls: usize = 0,
    fail_at: ?usize = null,
    committed_len: ?u64 = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 503 };
    }

    fn writeAt(context: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (offset != self.base + self.position or input.len == 0 or input.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        var size = @min(input.len, 257);
        if (self.fail_at) |position| {
            if (self.position == position) {
                self.fail_at = null;
                return error.SinkWriteFailed;
            }
            size = @min(size, position - self.position);
        }
        @memcpy(self.bytes[self.position..][0..size], input[0..size]);
        self.position += size;
        return size;
    }

    fn setLen(context: *anyopaque, len: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(context));
        self.committed_len = len;
    }
};

const Boundaries = struct { first_end: usize, second_end: usize };

pub fn contracts(comptime D: type) !void {
    var retained: [history_len]u8 align(@alignOf(D.EncodeMemoryProfile)) = undefined;
    var random = std.Random.DefaultPrng.init(0xa7f77166258a4c09);
    random.random().bytes(&retained);
    var wire: [1024]u8 = undefined;
    var encoded = Output{ .base = wire_base, .bytes = &wire, .fail_at = 3 };
    const boundaries = try encodePair(D, &retained, &encoded);
    try decodePair(D, &retained, wire[0..encoded.position], boundaries);
    try wrappedEncoders(D);
    try deflate64History(D);
}

fn encodePair(comptime D: type, retained: []align(@alignOf(D.EncodeMemoryProfile)) u8, encoded: *Output) !Boundaries {
    const Encoder = D.RawDeflateSourceEncoder;
    const Options = D.RawDeflateIncrementalBestEncoder.Options;
    const next_options: Options = .{
        .block_len = next_len + 9,
        .max_input_len = next_len + 1,
        .compression = try D.optionsForZlibLevel(1),
    };
    var scratch: [@sizeOf(D.EncodeMemoryProfile)]u8 align(@alignOf(D.EncodeMemoryProfile)) = undefined;
    var input = Input{ .base = input_base, .bytes = retained };
    const source = input.source();
    const sink = encoded.sink();
    var encoder = try Encoder.init(t.allocator, .{
        .encode = .{ .block_len = 512 },
        .expected_input_len = first_len,
        .dictionary = retained[0..preset_len],
        .output_offset = wire_base,
    }, &scratch);
    defer encoder.deinit();

    try t.expectError(error.InvalidStreamState, encoder.nextStreamKeepHistory(next_options, next_len));
    try encoder.setParams(.{ .level = 0 }, sink);
    try encoder.writeSource(source, .{ .offset = input_base + preset_len, .len = first_len }, sink);
    try t.expectError(error.SinkWriteFailed, encoder.finish(sink));
    const paused = encoder.snapshot();
    try t.expectEqual(@as(u64, 3), paused.output_written);
    try t.expectEqual(@as(u64, 0), paused.stream_count);
    try t.expect(paused.pending_output > 0 and !paused.done);
    const paused_writes = encoded.calls;
    try t.expectError(error.InvalidStreamState, encoder.nextStreamKeepHistory(next_options, next_len));
    try t.expectEqual(paused, encoder.snapshot());
    try t.expectEqual(paused_writes, encoded.calls);

    const first = try encoder.finish(sink);
    const first_end = encoded.position;
    const completed = encoder.snapshot();
    try t.expectEqual(@as(u64, first_len), first.input_read);
    try t.expectEqual(@as(u64, first_end), first.output_written);
    try t.expectEqual(wire_base + first_end, first.next_output_offset);
    try t.expectEqual(@as(u64, 1), first.stream_count);
    try t.expectEqual(@as(?Encoder.Params, .{ .level = 0 }), completed.active_params);

    const scratch_before = scratch;
    const preset_before = retained[0..preset_len].*;
    var invalid_options = next_options;
    invalid_options.compression.memory_profile = @ptrCast(&scratch);
    try t.expectError(error.InvalidBlockPlan, encoder.nextStreamKeepHistory(invalid_options, next_len));
    invalid_options.compression.memory_profile = @ptrCast(retained.ptr);
    try t.expectError(error.InvalidBlockPlan, encoder.nextStreamKeepHistory(invalid_options, next_len));
    try t.expectError(error.InvalidBlockPlan, encoder.nextStreamKeepHistory(.{ .block_len = 0 }, next_len));
    try t.expectError(error.OutputLimitExceeded, encoder.nextStreamKeepHistory(next_options, next_len + 2));
    try t.expectEqualSlices(u8, &scratch_before, &scratch);
    try t.expectEqualSlices(u8, &preset_before, retained[0..preset_len]);
    try t.expectEqual(completed, encoder.snapshot());
    try t.expectEqual(first, try encoder.finish(sink));

    try encoder.nextStreamKeepHistory(next_options, next_len);
    var expected = completed;
    expected.done = false;
    expected.stream_input = 0;
    expected.active_params = null;
    try t.expectEqual(expected, encoder.snapshot());
    const reads = input.calls;
    const writes = encoded.calls;
    try t.expectError(error.SizeMismatch, encoder.writeSource(source, .{ .offset = input_base, .len = next_len + 1 }, sink));
    try t.expectError(error.SizeMismatch, encoder.finish(sink));
    try t.expectEqual(expected, encoder.snapshot());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, encoded.calls);

    // This prefix crosses the retained preset and the previous stream's plaintext.
    try encoder.writeSource(source, .{ .offset = input_base, .len = next_len }, sink);
    const second = try encoder.finish(sink);
    const second_end = encoded.position;
    try t.expectEqual(@as(u64, first_len + next_len), second.input_read);
    try t.expectEqual(@as(u64, second_end), second.output_written);
    try t.expectEqual(wire_base + second_end, second.next_output_offset);
    try t.expectEqual(@as(u64, 2), second.stream_count);
    try t.expectEqual(@as(u64, next_len), encoder.snapshot().stream_input);

    try encoder.nextStreamKeepHistory(.{}, null);
    const third = try encoder.finish(sink);
    try t.expectEqual(second.input_read, third.input_read);
    try t.expectEqual(@as(u64, encoded.position), third.output_written);
    try t.expectEqual(wire_base + encoded.position, third.next_output_offset);
    try t.expectEqual(@as(u64, 3), third.stream_count);
    try t.expectEqual(@as(?u64, null), encoded.committed_len);
    return .{ .first_end = first_end, .second_end = second_end };
}

fn decodePair(comptime D: type, retained: []const u8, wire: []const u8, boundaries: Boundaries) !void {
    const Decoder = D.RawDeflateSourceDecoder;
    const window = D.RawDeflateIncrementalFixedLiteralDecoder.required_history_len;
    var history: [window]u8 = undefined;
    var scratch: [1024]u8 = undefined;
    var decoded: [first_len + next_len]u8 = undefined;
    var output = Output{ .base = output_base, .bytes = &decoded, .fail_at = 11 };
    var input = Input{ .base = wire_base, .bytes = wire };
    const source = input.source();
    const sink = output.sink();
    const preset = retained[0..preset_len];
    var decoder = try Decoder.initWithDictionary(.{
        .input_offset = wire_base,
        .output_offset = output_base,
        .expected_output_len = first_len,
        .max_output_len = first_len,
        .max_distance = 0,
    }, &history, &scratch, preset);
    const second_size = boundaries.second_end - boundaries.first_end;
    const next: Decoder.Options = .{
        .input_offset = wire_base + boundaries.first_end,
        .input_len = second_size,
        .output_offset = output_base + first_len,
        .expected_output_len = next_len,
        .max_output_len = next_len,
        .max_distance = history_len,
    };
    try t.expectError(error.InvalidStreamState, decoder.nextStreamKeepHistory(next));
    try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
    const paused = decoder.snapshot();
    try t.expectEqual(@as(u64, 11), paused.output_written);
    try t.expect(paused.pending_output > 0 and !paused.done);
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectEqual(wire.len, input.last_size);
    try t.expectError(error.InvalidStreamState, decoder.nextStreamKeepHistory(next));
    try t.expectEqual(paused, decoder.snapshot());

    const first = try decoder.pump(source, sink);
    try expectDecodeResult(first, wire_base, boundaries.first_end, output_base, first_len);
    try t.expectEqualSlices(u8, retained[preset_len..], decoded[0..first_len]);
    const complete = decoder.snapshot();
    try t.expect(complete.done);
    try t.expectEqual(@as(u64, wire.len), complete.input_read + complete.buffered_input);
    try t.expectEqual(@as(usize, 1), input.calls);

    try t.expectError(error.IntegerOverflow, decoder.nextStreamKeepHistory(.{ .input_offset = std.math.maxInt(u64), .input_len = 1 }));
    try t.expectError(error.IntegerOverflow, decoder.nextStreamKeepHistory(.{ .output_offset = std.math.maxInt(u64), .expected_output_len = 1 }));
    try t.expectError(error.InvalidBlockPlan, decoder.nextStreamKeepHistory(.{ .expected_output_len = 2, .max_output_len = 1 }));
    try t.expectError(error.InvalidBlockPlan, decoder.nextStreamKeepHistory(.{ .max_distance = window + 1 }));
    try t.expectEqual(complete, decoder.snapshot());
    const writes = output.calls;
    try t.expectEqual(first, try decoder.pump(source, sink));
    try t.expectEqual(writes, output.calls);

    var from_result = next;
    from_result.input_offset = first.next_input_offset;
    from_result.output_offset = first.next_output_offset;
    try decoder.nextStreamKeepHistory(from_result);
    try t.expectEqual(Decoder.Snapshot{
        .input_read = 0,
        .decoded_output = 0,
        .output_written = 0,
        .buffered_input = 0,
        .pending_output = 0,
        .done = false,
    }, decoder.snapshot());
    input.allowed_end = boundaries.second_end;
    const second = try decoder.pump(source, sink);
    try expectDecodeResult(second, first.next_input_offset, second_size, first.next_output_offset, next_len);
    try t.expectEqual(@as(usize, 2), input.calls);
    try t.expectEqual(first.next_input_offset, input.last_offset);
    try t.expectEqual(second_size, input.last_size);
    try t.expectEqualSlices(u8, retained[0..next_len], decoded[first_len..]);

    input.allowed_end = null;
    const last: Decoder.Options = .{
        .input_offset = second.next_input_offset,
        .output_offset = second.next_output_offset,
        .expected_output_len = 0,
        .max_output_len = 0,
        .max_distance = 0,
    };
    try decoder.nextStreamKeepHistory(last);
    try expectDecodeResult(try decoder.pump(source, sink), second.next_input_offset, wire.len - boundaries.second_end, second.next_output_offset, 0);
    try t.expectEqual(@as(?u64, null), output.committed_len);

    // Independently supplying either half of the old history still leaves
    // the continuation's first match beyond the available history.
    for ([_][]const u8{ "", preset, retained[preset_len..] }) |dictionary| {
        var fresh = try Decoder.initWithDictionary(next, &history, &scratch, dictionary);
        output.position = first_len;
        try t.expectError(error.InvalidMatch, fresh.pump(source, sink));
        try t.expectError(error.InvalidStreamState, fresh.nextStreamKeepHistory(last));
    }
}

fn expectDecodeResult(result: DecodeResult, input_offset: u64, input_len: usize, output_offset: u64, output_len: usize) !void {
    try t.expectEqual(DecodeResult{
        .input_read = input_len,
        .output_written = output_len,
        .next_input_offset = input_offset + input_len,
        .next_output_offset = output_offset + output_len,
    }, result);
}

fn wrappedEncoders(comptime D: type) !void {
    var scratch: [3]u8 = undefined;
    var bytes: [64]u8 = undefined;
    inline for (.{ D.ZlibSourceEncoder, D.GzipSourceEncoder }) |Encoder| {
        var output = Output{ .base = wire_base, .bytes = &bytes };
        var encoder = try Encoder.init(t.allocator, .{ .output_offset = wire_base }, &scratch);
        defer encoder.deinit();
        const first = try encoder.finish(output.sink());
        const done = encoder.snapshot();
        try t.expectError(error.InvalidStreamState, encoder.nextStreamKeepHistory(.{}, 0));
        try t.expectEqual(done, encoder.snapshot());
        try t.expectEqual(first, try encoder.finish(output.sink()));
        try encoder.nextStream(.{}, 0, "");
        try t.expectEqual(@as(u64, 2), (try encoder.finish(output.sink())).stream_count);
    }
}

fn deflate64History(comptime D: type) !void {
    const deflate64 = @import("../../deflate64.zig");
    const Decoder = deflate64.SourceDecoder;
    const window = deflate64.IncrementalDecoder.required_history_len;
    // Independent final fixed block with a length-three match at distance 65536.
    const continuation = "\x03\xfe\xff\x1f\x00";
    var plain: [window + 3]u8 = @splat('q');
    @memcpy(plain[3..6], "ABC");
    const wire = try D.encodeRawStoredSplitAlloc(t.allocator, &plain, 16001);
    defer t.allocator.free(wire);

    var history: [window]u8 = undefined;
    var scratch: [509]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;
    var input = Input{ .base = wire_base, .bytes = wire };
    var output = Output{ .base = output_base, .bytes = &decoded };
    var decoder = try Decoder.init(.{
        .input_offset = wire_base,
        .input_len = wire.len,
        .output_offset = output_base,
        .max_distance = 0,
    }, &history, &scratch);
    const first = try decoder.pump(input.source(), output.sink());
    try expectDecodeResult(first, wire_base, wire.len, output_base, plain.len);
    try t.expectEqualSlices(u8, &plain, &decoded);

    var tail_input = Input{ .base = first.next_input_offset + 19, .bytes = continuation };
    var suffix: [3]u8 = undefined;
    var tail_output = Output{ .base = first.next_output_offset + 7, .bytes = &suffix };
    try decoder.nextStreamKeepHistory(.{
        .input_offset = tail_input.base,
        .input_len = continuation.len,
        .output_offset = tail_output.base,
        .expected_output_len = suffix.len,
        .max_distance = window,
    });
    try expectDecodeResult(try decoder.pump(tail_input.source(), tail_output.sink()), tail_input.base, continuation.len, tail_output.base, suffix.len);
    try t.expectEqualSlices(u8, "ABC", &suffix);
}
