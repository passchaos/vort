//! Complete-element checkpoints and one-element source-to-sink decoding.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

const TrackingSink = struct {
    output: []u8,
    base: u64,
    position: usize = 0,
    stop_after: ?usize = null,
    calls: usize = 0,
    finish_calls: usize = 0,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        const stop = self.stop_after orelse self.output.len;
        if (offset != self.base + self.position or bytes.len == 0 or bytes.len > 3 or self.position >= stop)
            return error.SinkWriteFailed;
        const written = @min(bytes.len, stop - self.position, 2);
        @memcpy(self.output[self.position..][0..written], bytes[0..written]);
        self.position += written;
        return written;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.finish_calls += 1;
        return error.SinkWriteFailed;
    }
};

const Storage = struct {
    history: [32]u8 = undefined,
    staging: [32]u8 = undefined,
    literal: [17]u8 = undefined,
    sequence: [17]u8 = undefined,
    frame: [32]u8 = undefined,

    fn workspace(self: *Storage, comptime Z: type) Z.SourceFrameWorkspace {
        return .{
            .history = &self.history,
            .staging = &self.staging,
            .literal_page = &self.literal,
            .sequence_page = &self.sequence,
        };
    }
};

fn init(comptime Z: type, comptime verified: bool, decoder: *Z.SourceSinkDecoder, source: Z.ByteSource, storage: *Storage, options: Z.SourceSinkDecoder.Options) Z.SourceSinkDecoder.Error!void {
    if (verified) return decoder.initVerified(source, storage.workspace(Z), &storage.frame, options);
    return decoder.init(source, storage.workspace(Z), options);
}

fn span(start: usize, end: usize) common.Span {
    return .{ .offset = start, .len = end - start };
}

fn resultAt(comptime Z: type, options: Z.SourceSinkDecoder.Options, checkpoint: Z.SourceStreamCheckpoint) Z.SourceSinkDecoder.Result {
    return .{
        .input_read = checkpoint.compressed_offset - options.input_offset,
        .output_written = checkpoint.decoded_len,
        .next_input_offset = checkpoint.compressed_offset,
        .next_output_offset = options.output_offset + checkpoint.decoded_len,
        .data_frames = checkpoint.data_frames,
        .skippable_frames = checkpoint.skippable_frames,
        .skippable_bytes = checkpoint.skippable_bytes,
    };
}

fn expectNext(comptime Z: type, decoder: *Z.SourceSinkDecoder, sink: byte_sink.Sink, options: Z.SourceSinkDecoder.Options, checkpoint: Z.SourceStreamCheckpoint) !void {
    const result = (try decoder.pumpNext(sink)) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(resultAt(Z, options, checkpoint), result);
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
}

fn expectEof(comptime Z: type, decoder: *Z.SourceSinkDecoder, target: *TrackingSink, options: Z.SourceSinkDecoder.Options, checkpoint: Z.SourceStreamCheckpoint) !void {
    const writes = target.calls;
    try t.expectEqual(@as(?Z.SourceSinkDecoder.Result, null), try decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(?Z.SourceSinkDecoder.Result, null), try decoder.pumpNext(target.sink()));
    try t.expectEqualDeep(resultAt(Z, options, checkpoint), try decoder.pump(target.sink()));
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expect(decoder.snapshot().done);
    try t.expectEqual(writes, target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
}

fn expectRejectedCheckpoint(comptime Z: type, comptime verified: bool, input: *common.TrackingSource, storage: *Storage, options: Z.SourceSinkDecoder.Options, checkpoint: Z.SourceStreamCheckpoint, error_set: Z.SourceSinkDecoder.Error) !void {
    var changed = options;
    changed.checkpoint = checkpoint;
    const reads = input.calls;
    var decoder: Z.SourceSinkDecoder = undefined;
    try t.expectError(error_set, init(Z, verified, &decoder, input.source(), storage, changed));
    try t.expectEqual(reads, input.calls);
}

fn elementsAndReplay(comptime Z: type, comptime verified: bool) !void {
    const first = "completed";
    const second_raw = "replay";
    const second = second_raw ++ "zzzzz";
    const plain = first ++ second;
    const skipped = "skip payload";
    const output_base: u64 = (1 << 40) + 19;

    var fixture: common.Fixture = .{};
    fixture.appendSlice("outside prefix");
    const input_start = fixture.len;
    common.appendDataHeader(&fixture, 0x20, null, first.len);
    common.appendRawBlock(&fixture, first, true);
    const first_end = common.appendSkippable(&fixture, 3, skipped);
    const second_start = fixture.len;
    common.appendDataHeader(&fixture, 0x24, null, second.len);
    const second_body = fixture.len;
    common.appendRawBlock(&fixture, second_raw, false);
    const second_block = fixture.len;
    common.appendRleBlock(&fixture, 'z', second.len - second_raw.len, true);
    const checksum = fixture.len;
    common.appendChecksum(&fixture, second);
    const second_end = fixture.len;
    common.appendDataHeader(&fixture, 0x20, null, 0);
    common.appendRawBlock(&fixture, "", true);
    const empty_end = common.appendSkippable(&fixture, 7, "");
    const input_end = fixture.len;
    fixture.appendSlice("outside suffix");

    const options: Z.SourceSinkDecoder.Options = .{
        .input_offset = input_start,
        .input_len = input_end - input_start,
        .output_offset = output_base,
        .decode = .{ .max_frames = 5, .total_decoded_max = plain.len, .max_skippable_bytes = skipped.len },
    };
    const after_first: Z.SourceStreamCheckpoint = .{
        .compressed_offset = first_end,
        .decoded_len = first.len,
        .data_frames = 1,
    };
    var before_second = after_first;
    before_second.compressed_offset = second_start;
    before_second.skippable_frames = 1;
    before_second.skippable_bytes = skipped.len;
    var after_second = before_second;
    after_second.compressed_offset = second_end;
    after_second.decoded_len = plain.len;
    after_second.data_frames = 2;
    var after_empty = after_second;
    after_empty.compressed_offset = empty_end;
    after_empty.data_frames = 3;
    var end = after_empty;
    end.compressed_offset = input_end;
    end.skippable_frames = 2;

    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{ span(0, input_start), span(first_end, fixture.len) },
    };
    const source = input.source();
    var output: [plain.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .base = output_base };
    var original_storage: Storage = .{};
    var original: Z.SourceSinkDecoder = undefined;
    try init(Z, verified, &original, source, &original_storage, options);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{ .compressed_offset = input_start }, original.checkpoint());
    try t.expectEqual(@as(usize, 0), input.calls);
    try expectNext(Z, &original, target.sink(), options, after_first);
    try t.expectEqualStrings(first, output[0..first.len]);

    const writes = target.calls;
    input.forbidden = &.{ span(0, first_end), span(second_start - skipped.len, fixture.len) };
    try expectNext(Z, &original, target.sink(), options, before_second);
    try t.expectEqual(writes, target.calls);

    // Pause verification at the checksum, then pause either mode partway through publication.
    if (verified) {
        input.forbidden = &.{ span(0, second_start), span(checksum, fixture.len) };
        try t.expectError(error.SourceReadFailed, original.pumpNext(target.sink()));
        try t.expect(input.forbidden_read);
        try t.expectEqualDeep(before_second, original.checkpoint());
        try t.expectEqual(writes, target.calls);
        input.forbidden_read = false;
    }
    input.forbidden = &.{ span(0, second_start), span(if (verified) second_end else second_block, fixture.len) };
    target.stop_after = first.len + 2;
    try t.expectError(error.SinkWriteFailed, original.pumpNext(target.sink()));
    try t.expect(!input.forbidden_read);
    const checkpoint = original.checkpoint();
    try t.expectEqualDeep(before_second, checkpoint);
    try t.expectEqual(@as(Count, first.len + 2), original.snapshot().output_written);
    try t.expectEqual(@as(Count, first.len), original.snapshot().complete_output_written);
    try t.expectEqualStrings(plain[0 .. first.len + 2], output[0 .. first.len + 2]);
    try t.expect(std.mem.allEqual(u8, output[first.len + 2 ..], canary));

    var storage: Storage = .{};
    var resumed: Z.SourceSinkDecoder = undefined;
    var restart = options;
    restart.checkpoint = checkpoint;
    input.forbidden = &.{ span(0, second_start), span(second_body, fixture.len) };
    for ([_]Z.SourceStreamDecodeOptions{
        .{ .max_frames = 2 },
        .{ .total_decoded_max = plain.len - 1 },
    }) |decode| {
        var limited = restart;
        limited.decode = decode;
        const calls = target.calls;
        try init(Z, verified, &resumed, source, &storage, limited);
        try t.expectError(error.OutputLimitExceeded, resumed.pumpNext(target.sink()));
        try t.expectEqualDeep(checkpoint, resumed.checkpoint());
        try t.expectEqual(calls, target.calls);
        try t.expect(!input.forbidden_read);
    }

    var invalid = checkpoint;
    invalid.format = .magicless;
    try expectRejectedCheckpoint(Z, verified, &input, &storage, options, invalid, error.InvalidBlockPlan);
    invalid = checkpoint;
    invalid.compressed_offset = input_start - 1;
    try expectRejectedCheckpoint(Z, verified, &input, &storage, options, invalid, error.RangeOutOfBounds);
    invalid.compressed_offset = input_end + 1;
    try expectRejectedCheckpoint(Z, verified, &input, &storage, options, invalid, error.RangeOutOfBounds);
    var overflow = options;
    overflow.output_offset = std.math.maxInt(u64) - @as(u64, first.len) + 1;
    try expectRejectedCheckpoint(Z, verified, &input, &storage, overflow, checkpoint, error.IntegerOverflow);
    for ([_]Z.SourceStreamDecodeOptions{
        .{ .max_frames = 1 },
        .{ .total_decoded_max = first.len - 1 },
        .{ .max_skippable_bytes = skipped.len - 1 },
    }) |decode| {
        var limited = options;
        limited.decode = decode;
        try expectRejectedCheckpoint(Z, verified, &input, &storage, limited, checkpoint, error.OutputLimitExceeded);
    }

    // A new object skips the completed elements and overwrites the partial frame at its original sink offset.
    @memset(output[first.len..][0..2], canary);
    target.position = first.len;
    target.stop_after = null;
    input.forbidden = &.{ span(0, second_start), span(second_end, fixture.len) };
    const reads = input.calls;
    try init(Z, verified, &resumed, source, &storage, restart);
    try t.expectEqual(reads, input.calls);
    try t.expectEqualDeep(checkpoint, resumed.checkpoint());
    try t.expectEqualDeep(Z.SourceSinkDecoder.Snapshot{
        .next_input_offset = second_start,
        .next_output_offset = output_base + first.len,
        .output_written = first.len,
        .complete_output_written = first.len,
        .pending_output = 0,
        .data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = skipped.len,
        .done = false,
    }, resumed.snapshot());
    try expectNext(Z, &resumed, target.sink(), options, after_second);
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqual(canary, output[plain.len]);

    const final_writes = target.calls;
    input.forbidden = &.{ span(0, second_end), span(empty_end, fixture.len) };
    try expectNext(Z, &resumed, target.sink(), options, after_empty);
    input.forbidden = &.{ span(0, empty_end), span(input_end, fixture.len) };
    try expectNext(Z, &resumed, target.sink(), options, end);
    try t.expectEqual(final_writes, target.calls);
    try t.expect(!input.forbidden_read);
    input.forbidden = &.{span(0, fixture.len)};
    const completed_reads = input.calls;
    try expectEof(Z, &resumed, &target, options, end);
    try t.expectEqual(completed_reads, input.calls);

    // The slice progress API understands the same absolute checkpoint and can pass one back to a sink decoder.
    var bounded_source = source;
    bounded_source.len = input_end;
    var tail: [second.len]u8 = undefined;
    input.forbidden = &.{ span(0, second_start), span(input_end, fixture.len) };
    const outcome = Z.decodeSourceStreamIntoWithProgress(bounded_source, &tail, storage.workspace(Z), options.decode, checkpoint);
    try t.expect(outcome == .complete);
    try t.expectEqualDeep(Z.SourceStreamProgress{
        .checkpoint = end,
        .output_written = second.len,
        .complete_output_written = second.len,
    }, outcome.complete);
    try t.expectEqualStrings(second, &tail);
    try t.expect(!input.forbidden_read);

    restart.checkpoint = outcome.complete.checkpoint;
    input.forbidden = &.{span(0, fixture.len)};
    const eof_reads = input.calls;
    try init(Z, verified, &resumed, source, &storage, restart);
    try expectEof(Z, &resumed, &target, options, end);
    try t.expectEqual(eof_reads, input.calls);
}

const SparseSource = struct {
    const base: u64 = (1 << 32) + 17;
    const first = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const second = "\x51\x2a\x4d\x18\x03\x00\x00\x00";
    const third = "\x52\x2a\x4d\x18\x02\x00\x00\x00";
    const first_len: Count = std.math.maxInt(u32);
    const second_start = base + first.len + first_len;
    const third_start = second_start + second.len + 3;
    const end = third_start + third.len + 2;

    minimum: u64 = base,
    maximum: u64 = end,
    calls: usize = 0,

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *SparseSource = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset < self.minimum or offset >= self.maximum) return error.SourceReadFailed;
        for ([_]u64{ base, second_start, third_start }, [_][]const u8{ first, second, third }) |start, bytes| {
            if (offset < start or offset - start >= bytes.len) continue;
            const local: usize = @intCast(offset - start);
            const amount = @min(output.len, bytes.len - local, 2);
            @memcpy(output[0..amount], bytes[local..][0..amount]);
            return amount;
        }
        return error.SourceReadFailed;
    }
};

fn wideSkippableQuota(comptime Z: type, comptime verified: bool) !void {
    var input: SparseSource = .{ .maximum = SparseSource.second_start };
    const source: Z.ByteSource = .{ .context = &input, .len = SparseSource.end, .read_at = SparseSource.readAt };
    const after_first: Z.SourceStreamCheckpoint = .{
        .compressed_offset = SparseSource.second_start,
        .skippable_frames = 1,
        .skippable_bytes = SparseSource.first_len,
    };
    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = SparseSource.third_start,
        .skippable_frames = 2,
        .skippable_bytes = SparseSource.first_len + 3,
    };
    const end: Z.SourceStreamCheckpoint = .{
        .compressed_offset = SparseSource.end,
        .skippable_frames = 3,
        .skippable_bytes = saved.skippable_bytes + 2,
    };
    const options: Z.SourceSinkDecoder.Options = .{
        .input_offset = SparseSource.base,
        .decode = .{ .max_frames = 3, .max_skippable_bytes = end.skippable_bytes },
    };
    var target: TrackingSink = .{ .output = &.{}, .base = 0 };
    var storage: Storage = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    try init(Z, verified, &decoder, source, &storage, options);
    try expectNext(Z, &decoder, target.sink(), options, after_first);
    input.minimum = SparseSource.second_start;
    input.maximum = SparseSource.third_start;
    try expectNext(Z, &decoder, target.sink(), options, saved);
    try t.expectEqual(@as(usize, 0), target.calls);

    const serialized = try std.json.Stringify.valueAlloc(t.allocator, decoder.checkpoint(), .{});
    defer t.allocator.free(serialized);
    const restored = try std.json.parseFromSlice(Z.SourceStreamCheckpoint, t.allocator, serialized, .{});
    defer restored.deinit();
    try t.expectEqualDeep(saved, restored.value);

    input.minimum = SparseSource.third_start;
    input.maximum = SparseSource.end;
    var restarted = options;
    restarted.checkpoint = restored.value;
    restarted.decode.max_skippable_bytes = end.skippable_bytes - 1;
    var resumed: Z.SourceSinkDecoder = undefined;
    try init(Z, verified, &resumed, source, &storage, restarted);
    try t.expectError(error.OutputLimitExceeded, resumed.pumpNext(target.sink()));
    try t.expectEqualDeep(saved, resumed.checkpoint());

    restarted.decode.max_skippable_bytes = end.skippable_bytes;
    try init(Z, verified, &resumed, source, &storage, restarted);
    try expectNext(Z, &resumed, target.sink(), options, end);
    const reads = input.calls;
    try expectEof(Z, &resumed, &target, options, end);
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
}

pub fn contracts(comptime Z: type) !void {
    inline for (.{ false, true }) |verified| {
        try elementsAndReplay(Z, verified);
        try wideSkippableQuota(Z, verified);
    }
}
