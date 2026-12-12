const std = @import("std");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;

const head = "the quick brown fox " ** 4;
const tail = "quot; and information " ** 2;
const plaintext = head ++ tail;
const prefix = "configured metadata";
const body = "callback metadata with no plaintext contribution\x00\xff" ** 4;
const output_base: u64 = (1 << 34) + 137;
const wide_offset: u64 = (1 << 33) + 581;

const Input = struct {
    bytes: []const u8,
    position: usize = 0,
    calls: usize = 0,
    fail_at: ?u64 = null,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = self.bytes.len, .read_at = readAt, .max_read_size = 3 };
    }

    fn readAt(raw: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (self.fail_at == offset) {
            self.fail_at = null;
            return error.SourceReadFailed;
        }
        if (offset != self.position or destination.len > self.bytes.len - self.position)
            return error.SourceReadFailed;
        @memcpy(destination, self.bytes[self.position..][0..destination.len]);
        self.position += destination.len;
        return destination.len;
    }
};

const Output = struct {
    bytes: [512]u8 = undefined,
    position: usize = 0,
    calls: usize = 0,
    fail_once: bool = false,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 5 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (self.fail_once) {
            self.fail_once = false;
            return error.SinkWriteFailed;
        }
        if (offset != output_base + self.position or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        const len = @min(bytes.len, 2);
        @memcpy(self.bytes[self.position..][0..len], bytes[0..len]);
        self.position += len;
        return len;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        return error.SinkWriteFailed;
    }

    fn written(self: *const Output) []const u8 {
        return self.bytes[0..self.position];
    }
};

pub fn contracts(comptime B: type) !void {
    inline for (.{ B.StoredSourceEncoder, B.SourceEncoder, B.StaticDictionarySourceEncoder }) |Encoder| {
        try invalidPledges(Encoder);
        for ([_]u64{ 0, wide_offset }) |offset| {
            var pledged: Output = .{};
            var baseline: Output = .{};
            try encode(Encoder, offset, &pledged, plaintext.len);
            try encode(Encoder, offset, &baseline, null);
            try t.expectEqualSlices(u8, baseline.written(), pledged.written());
            if (offset == 0) try expectDecoded(B, pledged.written());
        }
    }
}

fn invalidPledges(comptime Encoder: type) !void {
    var scratch: [5]u8 = undefined;
    var options: Encoder.Options = .{ .encode = .{ .max_input_len = 3, .expected_input_len = 4 } };
    try t.expectError(error.InvalidBlockPlan, Encoder.init(t.allocator, options, &scratch));

    options.encode.max_input_len = 4;
    options.encode.stream_offset = std.math.maxInt(u64) - 3;
    try t.expectError(error.IntegerOverflow, Encoder.init(t.allocator, options, &scratch));
}

fn encode(comptime Encoder: type, offset: u64, output: *Output, expected: ?u64) !void {
    var plain: Input = .{ .bytes = plaintext ++ "xy" };
    var metadata: Input = .{ .bytes = body };
    var scratch: [5]u8 = undefined;
    var encoder = try Encoder.init(t.allocator, .{
        .encode = .{
            .stream = .{ .window_bits = 10, .metadata = prefix },
            .stream_offset = offset,
            .block_len = 64,
            .max_input_len = plaintext.len + 1,
            .expected_input_len = expected,
        },
        .output_offset = output_base,
    }, &scratch);
    defer encoder.deinit();

    const sink = output.sink();
    const source = plain.source();
    if (expected != null) {
        const initial = encoder.snapshot();
        try t.expectError(error.SizeMismatch, encoder.finish(sink));
        try t.expectEqual(initial, encoder.snapshot());
        try t.expectEqual(@as(usize, 0), output.calls);
    }

    try encoder.writeSource(source, .{ .len = head.len }, sink);
    try encoder.flush(sink);
    try encoder.writeMetadata(metadata.source(), .{}, sink);
    const tail_range: Encoder.InputRange = .{ .offset = head.len, .len = tail.len };
    if (expected != null) {
        const before = encoder.snapshot();
        const reads = plain.calls;
        const writes = output.calls;
        try t.expectEqual(@as(u64, head.len), before.input_read);
        try t.expectEqual(@as(u64, body.len), before.metadata_read);
        try t.expectError(error.SizeMismatch, encoder.finish(sink));
        try t.expectError(error.SizeMismatch, encoder.writeSource(source, .{ .offset = head.len, .len = tail.len + 1 }, sink));
        try t.expectError(error.OutputLimitExceeded, encoder.writeSource(source, .{ .offset = head.len }, sink));
        var oversized_source = source;
        oversized_source.len = 1 << 40;
        try t.expectError(error.OutputLimitExceeded, encoder.writeSource(oversized_source, .{ .offset = head.len }, sink));
        try t.expectEqual(before, encoder.snapshot());
        try t.expectEqual(reads, plain.calls);
        try t.expectEqual(writes, output.calls);

        plain.fail_at = head.len + 3;
        try t.expectError(error.SourceReadFailed, encoder.writeSource(source, tail_range, sink));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(usize, head.len + 3), plain.position);
        try t.expectEqual(plain.position, paused.input_read + paused.buffered_input);
    }

    try encoder.writeSource(source, tail_range, sink);
    try t.expectEqual(@as(usize, plaintext.len), plain.position);
    if (expected != null) {
        output.fail_once = true;
        try t.expectError(error.SinkWriteFailed, encoder.finish(sink));
        const paused = encoder.snapshot();
        try t.expect(!paused.done and paused.pending_output != 0);
    }
    const result = try encoder.finish(sink);
    try t.expectEqual(Encoder.Result{
        .input_read = plaintext.len,
        .metadata_read = body.len,
        .output_written = output.position,
        .next_output_offset = output_base + output.position,
    }, result);
    try t.expect(encoder.snapshot().done);
    const writes = output.calls;
    try t.expectEqual(result, try encoder.finish(sink));
    try t.expectEqual(writes, output.calls);
}

fn expectDecoded(comptime B: type, wire: []const u8) !void {
    var history: [plaintext.len]u8 = undefined;
    var decoded: [plaintext.len + 1]u8 = undefined;
    var captured: [prefix.len + body.len]u8 = undefined;
    var lengths: [4]usize = undefined;
    var decoder = B.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
        .expected_output_len = plaintext.len,
        .metadata_output = &captured,
        .metadata_block_lengths = &lengths,
    });
    const step = try decoder.step(wire, &decoded);
    try t.expectEqual(.done, step.status);
    try t.expectEqualSlices(u8, plaintext, decoded[0..step.progress.output_written]);
    const snapshot = decoder.snapshot();
    try t.expectEqual(@as(u64, captured.len), snapshot.metadata_total);
    try t.expectEqual(captured.len, snapshot.metadata_written);
    try t.expectEqualSlices(u8, prefix ++ body, &captured);

    try t.expect(!snapshot.metadata_blocks_truncated);
    const expected_lengths = [_]usize{ prefix.len, body.len };
    var nonempty_count: usize = 0;
    // A flush can insert an empty metadata block to align the wire.
    for (lengths[0..snapshot.metadata_blocks_captured]) |len| {
        if (len == 0) continue;
        try t.expect(nonempty_count < expected_lengths.len);
        try t.expectEqual(expected_lengths[nonempty_count], len);
        nonempty_count += 1;
    }
    try t.expectEqual(expected_lengths.len, nonempty_count);
}
