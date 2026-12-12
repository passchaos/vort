const std = @import("std");
const t = std.testing;
const SliceSource = @import("../../io/source.zig").SliceSource;
const Sink = @import("../../io/sink.zig").Sink;

const output_base: u64 = (1 << 34) + 137;

const Stream = struct {
    plain: []const u8,
    prefix: []const u8,
    metadata: []const u8,
    window_bits: u5,
    block_len: usize,

    fn options(self: Stream, comptime Encoder: type) @FieldType(Encoder.Options, "encode") {
        return .{
            .stream = .{ .window_bits = self.window_bits, .metadata = self.prefix },
            .block_len = self.block_len,
            .max_input_len = self.plain.len + 1,
            .expected_input_len = self.plain.len,
        };
    }

    fn write(self: Stream, encoder: anytype, sink: Sink) !void {
        if (self.metadata.len != 0) {
            var metadata: SliceSource = .{ .bytes = self.metadata };
            try encoder.writeMetadata(metadata.source(), .{}, sink);
        }
        if (self.plain.len != 0) {
            var plain: SliceSource = .{ .bytes = self.plain };
            try encoder.writeSource(plain.source(), .{}, sink);
        }
    }
};

const Output = struct {
    bytes: [512]u8 = undefined,
    position: usize = 0,
    calls: usize = 0,
    fail_at: ?usize = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 7 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != output_base + self.position or bytes.len == 0 or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        var len = @min(bytes.len, 2);
        if (self.fail_at) |fault| {
            if (self.position == fault) {
                self.fail_at = null;
                return error.SinkWriteFailed;
            }
            len = @min(len, fault - self.position);
        }
        @memcpy(self.bytes[self.position..][0..len], bytes[0..len]);
        self.position += len;
        return len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }

    fn written(self: *const Output) []const u8 {
        return self.bytes[0..self.position];
    }
};

pub fn contracts(comptime B: type) !void {
    inline for (.{ B.StoredSourceEncoder, B.SourceEncoder, B.StaticDictionarySourceEncoder }) |Encoder| {
        try reuse(B, Encoder);
    }
}

noinline fn reuse(comptime B: type, comptime Encoder: type) !void {
    const first: Stream = .{
        .plain = "Brotli source data with a buffered final block.",
        .prefix = "first configured metadata",
        .metadata = "first callback metadata\x00\xff",
        .window_bits = 10,
        .block_len = 64,
    };
    const second: Stream = .{
        .plain = "quot; information and compression " ** 3,
        .prefix = "second prefix\xff",
        .metadata = "new callback metadata\x00",
        .window_bits = 15,
        .block_len = 32,
    };
    const empty: Stream = .{ .plain = "", .prefix = "", .metadata = "", .window_bits = 16, .block_len = 8 };
    var first_fresh: Output = .{};
    var second_fresh: Output = .{};
    var empty_fresh: Output = .{};
    const first_finish_start = try fresh(Encoder, first, &first_fresh);
    _ = try fresh(Encoder, second, &second_fresh);
    _ = try fresh(Encoder, empty, &empty_fresh);

    var scratch_profile: B.EncodeMemoryProfile = .{};
    const scratch = std.mem.asBytes(&scratch_profile)[0..9];
    var output: Output = .{};
    const sink = output.sink();
    var encoder = try Encoder.init(t.allocator, .{ .encode = first.options(Encoder), .output_offset = output_base }, scratch);
    defer encoder.deinit();
    const next = second.options(Encoder);

    const initial = encoder.snapshot();
    try t.expectError(error.InvalidStreamState, encoder.nextStream(next));
    try t.expectEqual(initial, encoder.snapshot());
    try first.write(&encoder, sink);
    const written = encoder.snapshot();
    const writes_before_finish = output.calls;
    try t.expectEqual(@as(u64, first.plain.len), written.stream_input);
    try t.expectEqual(@as(u64, 0), written.stream_count);
    try t.expectEqual(@as(u64, output.position), written.stream_output_written);
    try t.expectError(error.InvalidStreamState, encoder.nextStream(next));
    try t.expectEqual(written, encoder.snapshot());
    try t.expectEqual(writes_before_finish, output.calls);

    // Acknowledge part of the finish output before rejecting the last byte.
    try t.expectEqual(first_finish_start, output.position);
    try t.expect(first_fresh.position > first_finish_start + 1);
    output.fail_at = first_fresh.position - 1;
    try t.expectError(error.SinkWriteFailed, encoder.finish(sink));
    const paused = encoder.snapshot();
    const writes_at_fault = output.calls;
    try t.expect(!paused.done);
    try t.expectEqual(@as(u64, 0), paused.stream_count);
    try t.expectEqual(@as(u64, first.plain.len), paused.stream_input);
    try t.expectEqual(@as(u64, first_fresh.position - 1), paused.stream_output_written);
    try t.expectEqual(paused.stream_output_written, paused.output_written);
    try t.expectEqual(@as(u64, first_fresh.position), paused.encoded_output);
    try t.expectEqual(@as(usize, 1), paused.pending_output);
    try t.expectError(error.InvalidStreamState, encoder.nextStream(next));
    try t.expectEqual(paused, encoder.snapshot());
    try t.expectEqual(writes_at_fault, output.calls);

    const first_result = try encoder.finish(sink);
    try expectDone(&encoder, first_result, first.plain.len, first.metadata.len, first, 1, first_fresh.position, &output);
    const first_end = output.position;
    try t.expectEqualSlices(u8, first_fresh.written(), output.written());
    try expectDecoded(B, output.written(), first);

    // The completed stream has no live input in scratch. Restore the profile
    // before offering it as a deliberately conflicting writer for the next stream.
    scratch_profile = .{};
    const complete = encoder.snapshot();
    const complete_writes = output.calls;
    var invalid = next;
    invalid.stream.metadata = scratch[2..5];
    try t.expectError(error.InvalidBlockPlan, encoder.nextStream(invalid));
    invalid = next;
    invalid.stream.memory_profile = &scratch_profile;
    try t.expectError(error.InvalidBlockPlan, encoder.nextStream(invalid));
    if (comptime @hasField(@TypeOf(next.stream), "shared_dictionary")) {
        invalid = next;
        invalid.stream.shared_dictionary.raw_prefixes = &.{scratch[2..5]};
        try t.expectError(error.InvalidBlockPlan, encoder.nextStream(invalid));
    }
    invalid = next;
    invalid.max_input_len = second.plain.len - 1;
    try t.expectError(error.InvalidBlockPlan, encoder.nextStream(invalid));
    try t.expectEqual(complete, encoder.snapshot());
    try t.expectEqual(first_result, try encoder.finish(sink));
    try t.expectEqual(complete_writes, output.calls);

    try encoder.nextStream(next);
    try t.expectEqual(Encoder.Snapshot{
        .input_read = first_result.input_read,
        .metadata_read = first_result.metadata_read,
        .encoded_output = first_result.output_written,
        .output_written = first_result.output_written,
        .stream_count = 1,
        .stream_input = 0,
        .stream_output_written = 0,
        .buffered_input = 0,
        .pending_output = 0,
        .done = false,
    }, encoder.snapshot());
    const started = encoder.snapshot();
    try t.expectError(error.SizeMismatch, encoder.finish(sink));
    var oversized: SliceSource = .{ .bytes = second.plain ++ "!" };
    try t.expectError(error.SizeMismatch, encoder.writeSource(oversized.source(), .{}, sink));
    try t.expectEqual(started, encoder.snapshot());
    try t.expectEqual(complete_writes, output.calls);

    try second.write(&encoder, sink);
    const all_plain = first.plain.len + second.plain.len;
    const all_metadata = first.metadata.len + second.metadata.len;
    const second_result = try encoder.finish(sink);
    try expectDone(&encoder, second_result, all_plain, all_metadata, second, 2, second_fresh.position, &output);
    const second_end = output.position;
    const second_wire = output.written()[first_end..second_end];
    try t.expectEqualSlices(u8, second_fresh.written(), second_wire);
    try expectDecoded(B, second_wire, second);

    try encoder.nextStream(empty.options(Encoder));
    const empty_result = try encoder.finish(sink);
    try expectDone(&encoder, empty_result, all_plain, all_metadata, empty, 3, empty_fresh.position, &output);
    const empty_wire = output.written()[second_end..];
    try t.expectEqualSlices(u8, empty_fresh.written(), empty_wire);
    try expectDecoded(B, empty_wire, empty);
    const final_writes = output.calls;
    try t.expectEqual(empty_result, try encoder.finish(sink));
    try t.expectEqual(final_writes, output.calls);

    try expectCumulativeOutputLimit(Encoder, empty, empty_fresh.position);
}

fn expectCumulativeOutputLimit(comptime Encoder: type, stream: Stream, limit: u64) !void {
    var scratch: [9]u8 = undefined;
    const options = stream.options(Encoder);
    var encoder = try Encoder.init(t.allocator, .{ .encode = options, .output_offset = output_base, .max_output_len = limit }, &scratch);
    defer encoder.deinit();
    var output: Output = .{};
    const sink = output.sink();
    _ = try encoder.finish(sink);
    const calls = output.calls;
    try encoder.nextStream(options);
    try t.expectError(error.OutputLimitExceeded, encoder.finish(sink));
    const blocked = encoder.snapshot();
    try t.expectEqual(@as(u64, 1), blocked.stream_count);
    try t.expectEqual(limit, blocked.output_written);
    try t.expectEqual(@as(u64, 0), blocked.stream_output_written);
    try t.expect(blocked.pending_output != 0);
    try t.expectEqual(calls, output.calls);
}

fn fresh(comptime Encoder: type, stream: Stream, output: *Output) !usize {
    var scratch: [9]u8 = undefined;
    var encoder = try Encoder.init(t.allocator, .{ .encode = stream.options(Encoder), .output_offset = output_base }, &scratch);
    defer encoder.deinit();
    try stream.write(&encoder, output.sink());
    const finish_start = output.position;
    _ = try encoder.finish(output.sink());
    return finish_start;
}

fn expectDone(encoder: anytype, result: anytype, total_input: u64, total_metadata: u64, stream: Stream, streams: u64, stream_output: u64, output: *const Output) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = total_input,
        .metadata_read = total_metadata,
        .output_written = output.position,
        .next_output_offset = output_base + output.position,
    }, result);
    try t.expectEqual(@TypeOf(encoder.snapshot()){
        .input_read = total_input,
        .metadata_read = total_metadata,
        .encoded_output = output.position,
        .output_written = output.position,
        .stream_count = streams,
        .stream_input = stream.plain.len,
        .stream_output_written = stream_output,
        .buffered_input = 0,
        .pending_output = 0,
        .done = true,
    }, encoder.snapshot());
}

fn expectDecoded(comptime B: type, wire: []const u8, stream: Stream) !void {
    var history: [128]u8 = undefined;
    var decoded: [history.len + 1]u8 = undefined;
    var captured: [128]u8 = undefined;
    var decoder = B.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .expected_output_len = stream.plain.len,
        .metadata_output = &captured,
    });
    const step = try decoder.step(wire, &decoded);
    try t.expectEqual(.done, step.status);
    try t.expectEqual(wire.len, step.progress.input_read);
    try t.expectEqualSlices(u8, stream.plain, decoded[0..step.progress.output_written]);
    const metadata_len = decoder.snapshot().metadata_written;
    try t.expectEqual(stream.prefix.len + stream.metadata.len, metadata_len);
    try t.expectEqualSlices(u8, stream.prefix, captured[0..stream.prefix.len]);
    try t.expectEqualSlices(u8, stream.metadata, captured[stream.prefix.len..metadata_len]);
}
