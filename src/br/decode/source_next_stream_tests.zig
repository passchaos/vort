const std = @import("std");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("tests/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;

const Input = struct {
    bytes: []const u8,
    range_len: ?usize = null,
    position: usize = 0,
    calls: usize = 0,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt };
    }

    fn readAt(raw: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.calls += 1;
        const end = self.range_len orelse self.bytes.len;
        if (offset != input_base + self.position or destination.len == 0 or destination.len > end - self.position)
            return error.SourceReadFailed;
        @memcpy(destination, self.bytes[self.position..][0..destination.len]);
        self.position += destination.len;
        return destination.len;
    }
};

const Output = struct {
    bytes: []u8,
    writable_prefix: ?usize = null,
    position: usize = 0,
    calls: usize = 0,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 11 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != output_base + self.position or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        const n = @min(bytes.len, (self.writable_prefix orelse self.bytes.len) - self.position);
        if (n == 0) return error.SinkWriteFailed;
        @memcpy(self.bytes[self.position..][0..n], bytes[0..n]);
        self.position += n;
        return n;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn contracts(comptime B: type) !void {
    inline for (.{ B.SourceDecoder, B.CopySourceDecoder }) |Decoder| {
        try reuse(Decoder);
        try strictByDefault(Decoder);
        try cumulativeLimit(Decoder);
    }
    try ownedWorkingLimit(B.SourceDecoder);
    try replaceHistory(B.CopySourceDecoder, false);
    try replaceHistory(B.CopySourceDecoder, true);
    try replaceIncrementalHistory(B.IncrementalCopyStreamDecoder);
}

fn init(comptime Decoder: type, options: @FieldType(Decoder.Options, "decode"), input_len: ?u64, history: []u8, scratch: []u8) Decoder.Error!Decoder {
    const Storage = @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.?;
    return Decoder.init(.{
        .input_offset = input_base,
        .input_len = input_len,
        .output_offset = output_base,
        .decode = options,
    }, if (Storage == std.mem.Allocator) t.allocator else history, scratch);
}

fn expectResult(result: anytype, input_done: usize, output_done: usize, input_len: usize, output_len: usize) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .output_written = output_len,
        .next_input_offset = input_base + input_done + input_len,
        .next_output_offset = output_base + output_done + output_len,
    }, result);
}

noinline fn replaceHistory(comptime Decoder: type, comptime verified: bool) !void {
    const wire = "\x06" ++ fixtures.external ++ "\x06";
    var scratch: [wire.len]u8 = undefined;
    var history: [fixtures.external_plain.len]u8 = undefined;
    var stage: [fixtures.external_plain.len]u8 = undefined;
    var decoded: [fixtures.external_plain.len]u8 = undefined;
    var input: Input = .{ .bytes = wire };
    var output: Output = .{ .bytes = &decoded };
    const source = input.source();
    const sink = output.sink();
    const options: Decoder.Options = .{ .input_offset = input_base, .output_offset = output_base };
    var decoder = if (verified)
        try Decoder.initVerified(options, &.{}, &scratch, &stage)
    else
        try Decoder.init(options, &.{}, &scratch);
    defer decoder.deinit();

    try t.expectError(error.InvalidStreamState, decoder.nextStreamWithHistory(.{}, &history));
    const first = try decoder.pump(source, sink);
    try expectResult(first, 0, 0, 1, 0);
    const completed = decoder.snapshot();
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectError(error.InvalidBlockPlan, decoder.nextStreamWithHistory(.{}, scratch[0..1]));
    if (verified) try t.expectError(error.InvalidBlockPlan, decoder.nextStreamWithHistory(.{}, stage[0..1]));
    try t.expectError(error.IntegerOverflow, decoder.nextStreamWithHistory(.{ .expected_output_len = std.math.maxInt(u64) }, &history));
    try t.expectEqualDeep(completed, decoder.snapshot());
    try t.expectEqual(first, try decoder.pump(source, sink));
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);

    try decoder.nextStreamWithHistory(.{ .allow_trailing_data = true }, &history);
    try expectStart(&decoder, wire.len - 1, 1, 0, 1);
    output.writable_prefix = 2;
    try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
    const paused = decoder.snapshot();
    try t.expectError(error.InvalidStreamState, decoder.nextStreamWithHistory(.{}, history[0..1]));
    try t.expectEqualDeep(paused, decoder.snapshot());
    output.writable_prefix = null;
    const second = try decoder.pump(source, sink);
    try expectResult(second, 1, 0, fixtures.external.len, decoded.len);
    try t.expectEqualStrings(fixtures.external_plain, &decoded);
    const second_completed = decoder.snapshot();
    try t.expectError(error.OutputLimitExceeded, decoder.nextStreamWithHistory(.{ .max_total_output_len = decoded.len - 1 }, history[0..1]));
    try t.expectEqualDeep(second_completed, decoder.snapshot());
    try t.expectEqual(second, try decoder.pump(source, sink));

    try decoder.nextStreamWithHistory(.{}, history[0..1]);
    try expectStart(&decoder, 1, wire.len - 1, decoded.len, 2);
    try expectResult(try decoder.pump(source, sink), wire.len - 1, decoded.len, 1, 0);
    try t.expectEqual(@as(usize, 1), input.calls);
}

noinline fn replaceIncrementalHistory(comptime Decoder: type) !void {
    var decoder = Decoder.init(&.{});
    var history: [fixtures.external_plain.len]u8 = undefined;
    var decoded: [fixtures.external_plain.len]u8 = undefined;
    try t.expectError(error.InvalidBlockPlan, decoder.nextFrameWithHistory(.{}, &history));
    try t.expectEqual(.done, (try decoder.step("\x06", &.{})).status);
    const completed = decoder.snapshot();
    try t.expectError(error.InvalidBlockPlan, decoder.nextFrameWithHistory(.{ .metadata_output = history[0..1] }, &history));
    try t.expectEqualDeep(completed, decoder.snapshot());

    try decoder.nextFrameWithHistory(.{}, &history);
    const stepped = try decoder.step(&fixtures.external, &decoded);
    try t.expectEqual(.done, stepped.status);
    try t.expectEqual(fixtures.external.len, stepped.progress.input_read);
    try t.expectEqual(decoded.len, stepped.progress.output_written);
    try t.expectEqualStrings(fixtures.external_plain, &decoded);
    try t.expectEqual(@as(u64, 1 + fixtures.external.len), decoder.snapshot().total_compressed);
    try t.expectEqual(@as(u64, decoded.len), decoder.snapshot().total_output);
}

fn expectStart(decoder: anytype, buffered: usize, total_compressed: u64, total_output: u64, completed_streams: u64) !void {
    try t.expectEqual(@TypeOf(decoder.snapshot()){
        .input_read = 0,
        .decoded_output = 0,
        .output_written = 0,
        .buffered_input = buffered,
        .pending_output = 0,
        .done = false,
    }, decoder.snapshot());
    const state = decoder.decodeSnapshot();
    try t.expectEqual(total_compressed, state.total_compressed);
    try t.expectEqual(total_output, state.total_output);
    try t.expectEqual(completed_streams, state.frame_count);
    try t.expectEqual(@as(usize, 0), state.trailing_input_bytes);
}

fn expectDone(decoder: anytype, result: anytype, fetched: usize, preceding_input: usize, preceding_output: usize) !void {
    const transport = decoder.snapshot();
    const codec = decoder.decodeSnapshot();
    try t.expect(transport.done);
    try t.expectEqual(@as(usize, 0), transport.pending_output);
    try t.expectEqual(result.input_read + codec.trailing_input_bytes, transport.input_read);
    try t.expectEqual(@as(u64, fetched - preceding_input), transport.input_read + transport.buffered_input);
    try t.expectEqual(result.output_written, transport.decoded_output);
    try t.expectEqual(result.output_written, transport.output_written);
    try t.expectEqual(preceding_input + result.input_read, codec.total_compressed);
    try t.expectEqual(preceding_output + result.output_written, codec.total_output);
}

noinline fn reuse(comptime Decoder: type) !void {
    // This quality-five fixture from source_tests.zig accepts a whole byte
    // from the next stream when both are offered in one call.
    const first = "\x1b\xfa\x00\x00\x8c\xd4\x48\x4d\x73\xbb\xd6\xf1\x4a\x8c\x17\x00\x31\x5a\x00\xb1\x64";
    const first_plain = ("\x89\x5e\x3a\xf1" ** 63)[0..251];
    const second = fixtures.external;
    const second_plain = fixtures.external_plain;
    const third = "\x06";
    const joined = first ++ second ++ third;
    const plain = first_plain ++ second_plain;
    const following = @FieldType(Decoder.Options, "decode"){ .allow_trailing_data = true, .expected_output_len = second_plain.len };

    var history: [first_plain.len]u8 = undefined;
    var scratch_storage: [joined.len]u8 = @splat(0xa5);
    var decoded: [plain.len]u8 = undefined;
    for ([_]usize{ 1, first.len + 1, joined.len }) |width| {
        const scratch = scratch_storage[0..width];
        var input: Input = .{ .bytes = joined ++ "outside declared range", .range_len = joined.len };
        var output: Output = .{ .bytes = &decoded, .writable_prefix = first_plain.len - 1 };
        const source = input.source();
        const sink = output.sink();
        var decoder = try init(Decoder, .{
            .allow_trailing_data = true,
            .expected_output_len = first_plain.len,
            .max_total_output_len = plain.len,
        }, joined.len, &history, scratch);
        defer decoder.deinit();

        try t.expectError(error.InvalidStreamState, decoder.nextStream(following));
        try expectStart(&decoder, 0, 0, 0, 0);

        try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
        const paused = decoder.snapshot();
        const paused_codec = decoder.decodeSnapshot();
        try t.expectEqual(.done, paused_codec.phase);
        try t.expect(!paused.done);
        try t.expectEqual(@as(usize, 1), paused.pending_output);
        try t.expectEqual(@as(u64, first_plain.len), paused.decoded_output);
        try t.expectEqual(@as(u64, first_plain.len - 1), paused.output_written);
        const reads_at_fault = input.calls;
        try t.expectError(error.InvalidStreamState, decoder.nextStream(following));
        try t.expectEqual(paused, decoder.snapshot());
        try t.expectEqualDeep(paused_codec, decoder.decodeSnapshot());

        output.writable_prefix = null;
        const first_result = try decoder.pump(source, sink);
        try expectResult(first_result, 0, 0, first.len, first_plain.len);
        try expectDone(&decoder, first_result, input.position, 0, 0);
        try t.expectEqual(reads_at_fault, input.calls);
        try t.expectEqual(if (width == 1) first.len else width, input.position);
        try t.expectEqual(if (width == 1) first.len else 1, input.calls);
        const complete = decoder.snapshot();
        const complete_codec = decoder.decodeSnapshot();
        try t.expectEqual(width != 1, complete_codec.trailing_input_bytes > 0);
        try t.expectEqual(width == joined.len, complete.buffered_input > 0);
        try t.expectEqualSlices(u8, first_plain, decoded[0..output.position]);

        const retained = scratch_storage;
        var invalid = following;
        invalid.metadata_output = scratch[scratch.len - 1 ..];
        try t.expectError(error.InvalidBlockPlan, decoder.nextStream(invalid));
        invalid = following;
        invalid.max_total_output_len = first_plain.len - 1;
        try t.expectError(error.OutputLimitExceeded, decoder.nextStream(invalid));
        if (@hasField(@TypeOf(invalid), "max_working_memory")) {
            try t.expect(complete_codec.working_bytes > 0);
            invalid = following;
            invalid.max_working_memory = complete_codec.working_bytes - 1;
            try t.expectError(error.WorkingMemoryLimitExceeded, decoder.nextStream(invalid));
        }
        try t.expectEqual(complete, decoder.snapshot());
        try t.expectEqualDeep(complete_codec, decoder.decodeSnapshot());
        try t.expectEqual(retained, scratch_storage);
        const writes = output.calls;
        try t.expectEqual(first_result, try decoder.pump(source, sink));
        try t.expectEqual(writes, output.calls);
        try t.expectEqual(reads_at_fault, input.calls);

        try decoder.nextStream(following);
        try expectStart(&decoder, input.position - first.len, first.len, first_plain.len, 1);
        const second_result = try decoder.pump(source, sink);
        try expectResult(second_result, first.len, first_plain.len, second.len, second_plain.len);
        try expectDone(&decoder, second_result, input.position, first.len, first_plain.len);
        try t.expectEqualSlices(u8, plain, &decoded);

        try decoder.nextStream(.{});
        try expectStart(&decoder, input.position - first.len - second.len, first.len + second.len, plain.len, 2);
        const third_result = try decoder.pump(source, sink);
        try expectResult(third_result, first.len + second.len, plain.len, third.len, 0);
        try expectDone(&decoder, third_result, input.position, first.len + second.len, plain.len);
        try t.expectEqual(@as(u64, joined.len), decoder.decodeSnapshot().total_compressed);
        try t.expectEqual(@as(u64, 3), decoder.decodeSnapshot().frame_count);
        try t.expectEqual(joined.len, input.position);
        try t.expectEqual(try std.math.divCeil(usize, joined.len, width), input.calls);
    }
}

noinline fn strictByDefault(comptime Decoder: type) !void {
    const wire = "\x06\x06\x06";
    var scratch: [wire.len]u8 = undefined;
    for ([_]usize{ 1, wire.len }) |width| {
        var input: Input = .{ .bytes = wire };
        var output: Output = .{ .bytes = &.{} };
        const source = input.source();
        const sink = output.sink();
        var decoder = try init(Decoder, .{ .allow_trailing_data = true }, null, &.{}, scratch[0..width]);
        defer decoder.deinit();
        try expectResult(try decoder.pump(source, sink), 0, 0, 1, 0);
        try decoder.nextStream(.{});
        try t.expectError(error.TrailingData, decoder.pump(source, sink));
        try t.expectError(error.InvalidStreamState, decoder.nextStream(.{}));
        try t.expectEqual(@as(usize, 0), output.calls);
        try t.expectEqual(if (width == 1) 2 else wire.len, input.position);
    }
}

const budget_wire = "\x06\x06" ++ fixtures.external;

noinline fn cumulativeLimit(comptime Decoder: type) !void {
    var input: Input = .{ .bytes = budget_wire };
    var decoded: [fixtures.external_plain.len]u8 = undefined;
    var output: Output = .{ .bytes = &decoded };
    var history: [decoded.len]u8 = undefined;
    var scratch: [budget_wire.len]u8 = undefined;
    const source = input.source();
    const sink = output.sink();
    var decoder = try init(Decoder, .{ .allow_trailing_data = true }, null, &history, &scratch);
    defer decoder.deinit();
    try expectResult(try decoder.pump(source, sink), 0, 0, 1, 0);
    try decoder.nextStream(.{ .allow_trailing_data = true, .max_total_output_len = decoded.len - 1 });
    try expectResult(try decoder.pump(source, sink), 1, 0, 1, 0);
    try decoder.nextStream(.{ .expected_output_len = decoded.len });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(source, sink));
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expectEqual(@as(usize, 1), input.calls);
}

noinline fn ownedWorkingLimit(comptime Decoder: type) !void {
    const limits = [_]@FieldType(Decoder.Options, "decode"){
        .{ .allow_trailing_data = true, .max_working_memory = 0 },
        .{ .allow_trailing_data = true, .decode = .{ .max_total_working_memory = 0 } },
    };
    for (limits) |tight| {
        var input: Input = .{ .bytes = budget_wire };
        var decoded: [fixtures.external_plain.len]u8 = undefined;
        var output: Output = .{ .bytes = &decoded };
        var scratch: [budget_wire.len]u8 = undefined;
        const source = input.source();
        const sink = output.sink();
        var decoder = try init(Decoder, .{ .allow_trailing_data = true }, null, &.{}, &scratch);
        defer decoder.deinit();
        try expectResult(try decoder.pump(source, sink), 0, 0, 1, 0);
        try decoder.nextStream(tight);
        try expectResult(try decoder.pump(source, sink), 1, 0, 1, 0);
        try decoder.nextStream(.{ .expected_output_len = decoded.len });
        try t.expectError(error.WorkingMemoryLimitExceeded, decoder.pump(source, sink));
        try t.expectEqual(@as(usize, 0), output.calls);
        try t.expectEqual(@as(usize, 1), input.calls);
    }
}
