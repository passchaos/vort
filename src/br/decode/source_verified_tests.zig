const std = @import("std");
const core = @import("../../core.zig");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const t = std.testing;

const input_base: u64 = (1 << 32) + 101;
const output_base: u64 = (1 << 33) + 19;
const metadata = "\x00metadata\xff";
const plaintext = "helloABCdef";

pub fn contracts(comptime Br: type) !void {
    const wire = try Br.IncrementalTestSupport.encodeCompressedHelloThenMetadataAndStoredBlocks(t.allocator, metadata, &.{ "ABC", "def" });
    defer t.allocator.free(wire);
    const first = try Br.IncrementalTestSupport.encodeCompressedHello(t.allocator);
    defer t.allocator.free(first);
    inline for (.{ Br.SourceDecoder, Br.CopySourceDecoder }) |Decoder| {
        try retries(Decoder, wire);
        try refusedStreams(Decoder, wire);
        try reuse(Decoder, first, wire);
        try aliasChecks(Decoder);
        try empty(Decoder);
    }
}

const Input = struct {
    bytes: []const u8,
    position: usize = 0,
    calls: usize = 0,
    fail_at: ?usize = null,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt };
    }

    fn readAt(raw: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != input_base + self.position or destination.len == 0 or destination.len > self.bytes.len - self.position)
            return error.SourceReadFailed;
        var size = destination.len;
        if (self.fail_at) |failure| {
            if (self.position == failure) {
                self.fail_at = null;
                return error.SourceReadFailed;
            }
            size = @min(size, failure - self.position);
        }
        @memcpy(destination[0..size], self.bytes[self.position..][0..size]);
        self.position += size;
        return size;
    }
};

const Output = struct {
    bytes: []u8,
    written: usize = 0,
    calls: usize = 0,
    fail_at: ?usize = null,
    committed: ?u64 = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != output_base + self.written or bytes.len == 0 or bytes.len > @min(3, self.bytes.len - self.written))
            return error.SinkWriteFailed;
        var size = @min(2, bytes.len);
        if (self.fail_at) |failure| {
            if (self.written == failure) {
                self.fail_at = null;
                return error.SinkWriteFailed;
            }
            size = @min(size, failure - self.written);
        }
        @memcpy(self.bytes[self.written..][0..size], bytes[0..size]);
        self.written += size;
        return size;
    }

    fn setLen(raw: *anyopaque, len: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.committed = len;
    }
};

fn options(comptime Decoder: type) Decoder.Options {
    return .{ .input_offset = input_base, .output_offset = output_base, .decode = .{} };
}

fn storage(comptime Decoder: type, history: []u8) @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.? {
    const Storage = @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.?;
    return if (Storage == std.mem.Allocator) t.allocator else history;
}

fn expectUnpublished(decoder: anytype, output: *const Output) !void {
    const snapshot = decoder.snapshot();
    try t.expectEqual(@as(core.StreamCount, 0), snapshot.output_written);
    try t.expectEqual(@as(usize, 0), snapshot.pending_output);
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expect(!snapshot.done);
}

noinline fn retries(comptime Decoder: type, wire: []const u8) !void {
    var history: [32]u8 = undefined;
    var input_scratch: [64]u8 = undefined;
    var stream_scratch: [plaintext.len + 1]u8 = @splat(0xa5);
    var captured: [metadata.len]u8 = undefined;
    var decoded: [plaintext.len]u8 = @splat(0xb6);
    var input: Input = .{ .bytes = wire, .fail_at = wire.len - 1 };
    var output: Output = .{ .bytes = &decoded, .fail_at = 4 };
    var configured = options(Decoder);
    configured.decode.metadata_output = &captured;
    var decoder: Decoder = undefined;
    try decoder.initVerifiedInto(configured, storage(Decoder, &history), &input_scratch, stream_scratch[0..8]);
    defer decoder.deinit();
    const source = input.source();
    const sink = output.sink();

    try t.expectError(error.InvalidStreamState, decoder.pumpNextMetaBlock(source, sink));
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    try t.expectEqual(@as(?core.StreamCount, plaintext.len), decoder.requiredStreamScratchLen());
    try t.expectEqualStrings("helloABC", stream_scratch[0..8]);
    try expectUnpublished(&decoder, &output);
    const paused = decoder.snapshot();
    const reads = input.calls;
    try t.expectError(error.OutputTooSmall, decoder.replaceStreamScratch(stream_scratch[0..7]));
    try t.expectError(error.InvalidBlockPlan, decoder.replaceStreamScratch(input_scratch[0..plaintext.len]));
    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    try t.expectEqual(reads, input.calls);
    try t.expectEqualDeep(paused, decoder.snapshot());

    // Moving by one byte exercises overlapping replacement.
    try decoder.replaceStreamScratch(stream_scratch[1..]);
    try t.expectEqual(@as(?core.StreamCount, null), decoder.requiredStreamScratchLen());
    try t.expectEqualStrings("helloABC", stream_scratch[1..9]);
    try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
    try t.expectEqual(wire.len - 1, input.position);
    try t.expectEqualStrings(plaintext, stream_scratch[1..]);
    try t.expectEqualStrings(metadata, &captured);
    try expectUnpublished(&decoder, &output);

    try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
    try t.expectEqual(wire.len, input.position);
    try t.expectEqualStrings("hell", decoded[0..output.written]);
    const publishing = decoder.snapshot();
    try t.expectEqual(@as(core.StreamCount, 4), publishing.output_written);
    try t.expectEqual(plaintext.len - 4, publishing.pending_output);
    try t.expect(!publishing.done);
    try t.expectError(error.InvalidStreamState, decoder.nextStream(.{}));
    try t.expectError(error.InvalidStreamState, decoder.replaceStreamScratch(&stream_scratch));
    const final_reads = input.calls;
    const done = try decoder.pump(source, sink);
    try t.expectEqual(Decoder.Result{
        .input_read = wire.len,
        .output_written = plaintext.len,
        .next_input_offset = input_base + wire.len,
        .next_output_offset = output_base + plaintext.len,
    }, done);
    try t.expectEqualStrings(plaintext, &decoded);
    try t.expectEqual(final_reads, input.calls);
    try t.expect(decoder.snapshot().done);
    try t.expectEqual(@as(?u64, null), output.committed);
    const final_writes = output.calls;
    try t.expectEqual(done, try decoder.pump(source, sink));
    try t.expectEqual(final_reads, input.calls);
    try t.expectEqual(final_writes, output.calls);
    try sink.finish(done.next_output_offset);
    try t.expectEqual(@as(?u64, done.next_output_offset), output.committed);
}

noinline fn refusedStreams(comptime Decoder: type, wire: []const u8) !void {
    const bad_padding = try t.allocator.dupe(u8, wire);
    defer t.allocator.free(bad_padding);
    bad_padding[bad_padding.len - 1] |= 0x80;
    const trailing = try std.mem.concat(t.allocator, u8, &.{ wire, "suffix" });
    defer t.allocator.free(trailing);
    const cases = [_]struct {
        bytes: []const u8,
        err: Decoder.Error,
        expected_output_len: ?core.StreamCount = null,
        expected_compressed_len: ?core.StreamCount = null,
        output_offset: u64 = output_base,
    }{
        .{ .bytes = bad_padding, .err = error.CorruptFrame },
        .{ .bytes = wire[0 .. wire.len - 1], .err = error.TruncatedFrame },
        .{ .bytes = trailing, .err = error.TrailingData },
        .{ .bytes = wire, .err = error.SizeMismatch, .expected_output_len = plaintext.len - 1 },
        .{ .bytes = trailing, .err = error.SizeMismatch, .expected_compressed_len = wire.len + 1 },
        .{ .bytes = wire, .err = error.IntegerOverflow, .output_offset = std.math.maxInt(u64) - 8 },
    };
    var history: [32]u8 = undefined;
    var input_scratch: [7]u8 = undefined;
    var stream_scratch: [plaintext.len]u8 = undefined;
    for (cases) |case| {
        var input: Input = .{ .bytes = case.bytes };
        var output: Output = .{ .bytes = &.{} };
        var configured = options(Decoder);
        configured.decode.expected_output_len = case.expected_output_len;
        configured.decode.expected_compressed_len = case.expected_compressed_len;
        configured.output_offset = case.output_offset;
        var decoder = try Decoder.initVerified(configured, storage(Decoder, &history), &input_scratch, &stream_scratch);
        defer decoder.deinit();
        try t.expectError(case.err, decoder.pump(input.source(), output.sink()));
        try expectUnpublished(&decoder, &output);
        try t.expectEqual(@as(?core.StreamCount, null), decoder.requiredStreamScratchLen());
        const reads = input.calls;
        try t.expectError(case.err, decoder.pump(input.source(), output.sink()));
        try t.expectEqual(reads, input.calls);
        try t.expectError(case.err, decoder.replaceStreamScratch(&stream_scratch));
        if (case.err == error.CorruptFrame or case.err == error.TrailingData)
            try t.expectEqualStrings(plaintext, &stream_scratch);
    }
}

noinline fn reuse(comptime Decoder: type, first: []const u8, second: []const u8) !void {
    const wire = try std.mem.concat(t.allocator, u8, &.{ first, second });
    defer t.allocator.free(wire);
    var history: [32]u8 = undefined;
    var input_scratch: [96]u8 = undefined;
    var stage: [plaintext.len]u8 = undefined;
    var decoded: [5 + plaintext.len]u8 = undefined;
    var configured = options(Decoder);
    configured.decode.allow_trailing_data = true;
    configured.decode.max_total_output_len = decoded.len - 1;
    var decoder = try Decoder.initVerified(configured, storage(Decoder, &history), &input_scratch, stage[0..5]);
    defer decoder.deinit();
    var input: Input = .{ .bytes = wire };
    var output: Output = .{ .bytes = &decoded };
    const source = input.source();
    const sink = output.sink();
    const prefix = try decoder.pump(source, sink);
    try t.expectEqual(input_base + first.len, prefix.next_input_offset);
    try t.expectEqual(output_base + 5, prefix.next_output_offset);
    try t.expectEqualStrings("hello", decoded[0..5]);
    try t.expectEqual(@as(usize, 1), input.calls);
    try decoder.nextStream(.{ .expected_output_len = plaintext.len, .retry_output_limits = true });
    try t.expectEqual(@as(core.StreamCount, 0), decoder.snapshot().input_read);
    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    try t.expectEqual(@as(?core.StreamCount, plaintext.len), decoder.requiredStreamScratchLen());
    try t.expectEqual(@as(core.StreamCount, 0), decoder.snapshot().input_read);
    try decoder.replaceStreamScratch(&stage);
    try t.expectError(error.OutputLimitExceeded, decoder.pump(source, sink));
    try t.expectEqual(@as(core.StreamCount, decoded.len), decoder.outputLimitFailure().?.required_total_output_len);
    try t.expectEqual(@as(usize, 5), output.written);
    try decoder.retryOutputLimits(.{ .max_total_output_len = decoded.len });
    const done = try decoder.pump(source, sink);
    try t.expectEqual(input_base + wire.len, done.next_input_offset);
    try t.expectEqual(output_base + decoded.len, done.next_output_offset);
    try t.expectEqualStrings("hello" ++ plaintext, &decoded);
    try t.expectEqual(@as(usize, 1), input.calls);
}

noinline fn aliasChecks(comptime Decoder: type) !void {
    const receiver = try t.allocator.create(Decoder);
    defer t.allocator.destroy(receiver);
    var input: [16]u8 = undefined;
    var history: [16]u8 = undefined;
    var stage: [16]u8 = undefined;
    const state = std.mem.asBytes(receiver)[0..8];
    try t.expectError(error.InvalidBlockPlan, receiver.initVerifiedInto(options(Decoder), storage(Decoder, &history), &input, state));
    try t.expectError(error.InvalidBlockPlan, receiver.initVerifiedInto(options(Decoder), storage(Decoder, &history), &input, input[1..]));
    if (@TypeOf(storage(Decoder, &history)) == []u8)
        try t.expectError(error.InvalidBlockPlan, receiver.initVerifiedInto(options(Decoder), &history, &input, history[1..]));
    var configured = options(Decoder);
    configured.decode.metadata_output = stage[0..7];
    try t.expectError(error.InvalidBlockPlan, receiver.initVerifiedInto(configured, storage(Decoder, &history), &input, &stage));
    try receiver.initVerifiedInto(options(Decoder), storage(Decoder, &history), &input, &stage);
    defer receiver.deinit();
    try t.expectError(error.InvalidBlockPlan, receiver.attachRawDictionary(stage[0..7]));
    try receiver.attachRawDictionary("prefix");
    try t.expectError(error.InvalidBlockPlan, receiver.replaceStreamScratch(@constCast("prefix")));
}

noinline fn empty(comptime Decoder: type) !void {
    var input: Input = .{ .bytes = "\x06" };
    var output: Output = .{ .bytes = &.{} };
    var page: [1]u8 = undefined;
    var decoder = try Decoder.initVerified(options(Decoder), storage(Decoder, &.{}), &page, &.{});
    defer decoder.deinit();
    const result = try decoder.pump(input.source(), output.sink());
    try t.expectEqual(input_base + 1, result.next_input_offset);
    try t.expectEqual(output_base, result.next_output_offset);
    try t.expect(decoder.snapshot().done);
    try t.expectEqual(@as(usize, 0), output.calls);
}
