//! Retrying stream quotas at a retained source-to-sink element header.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const Count = common.core.StreamCount;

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

const TrackingSink = struct {
    output: []u8 = &.{},
    written: usize = 0,
    calls: usize = 0,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.written or input.len > self.output.len - self.written)
            return error.SinkWriteFailed;
        @memcpy(self.output[self.written..][0..input.len], input);
        self.written += input.len;
        return input.len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn init(comptime Z: type, comptime verified: bool, decoder: *Z.SourceSinkDecoder, source: Z.ByteSource, storage: *Storage, options: Z.SourceSinkDecoder.Options) Z.SourceSinkDecoder.Error!void {
    if (verified) return decoder.initVerified(source, storage.workspace(Z), &storage.frame, options);
    return decoder.init(source, storage.workspace(Z), options);
}

fn expectPaused(comptime Z: type, decoder: *const Z.SourceSinkDecoder, expected: Z.SourceSinkDecoder.FrameAdmissionFailure, checkpoint: Z.SourceStreamCheckpoint) !void {
    try t.expectEqualDeep(expected, decoder.frameAdmissionFailure() orelse return error.TestUnexpectedResult);
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
}

const SparseSource = struct {
    const base: u64 = (1 << 32) + 17;
    const first = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const second = "\x55\x2a\x4d\x18\x03\x00\x00\x00";
    const third = "\x5f\x2a\x4d\x18\x02\x00\x00\x00";
    const first_len: Count = std.math.maxInt(u32);
    const second_offset = base + first.len + first_len;
    const third_offset = second_offset + second.len + 3;
    const end = third_offset + third.len + 2;

    next_read: u64 = base,
    calls: usize = 0,

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *SparseSource = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset < self.next_read) return error.SourceReadFailed;
        for ([_]u64{ base, second_offset, third_offset }, [_][]const u8{ first, second, third }) |start, header| {
            if (offset < start or offset - start >= header.len) continue;
            const local: usize = @intCast(offset - start);
            if (output.len > header.len - local) return error.SourceReadFailed;
            const amount = @min(output.len, 2);
            @memcpy(output[0..amount], header[local..][0..amount]);
            self.next_read = offset + amount;
            return amount;
        }
        return error.SourceReadFailed;
    }
};

fn wideSkippableQuota(comptime Z: type, comptime verified: bool) !void {
    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = SparseSource.third_offset,
        .skippable_frames = 2,
        .skippable_bytes = SparseSource.first_len + 3,
    };
    const total = saved.skippable_bytes + 2;
    var options: Z.SourceSinkDecoder.Options = .{
        .input_offset = SparseSource.base,
        .decode = .{ .max_frames = 2, .max_skippable_bytes = saved.skippable_bytes },
        .retry_frame_admission_limits = true,
    };
    var input: SparseSource = .{};
    const source: Z.ByteSource = .{ .context = &input, .len = SparseSource.end, .read_at = SparseSource.readAt };
    var storage: Storage = .{};
    var target: TrackingSink = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    try init(Z, verified, &decoder, source, &storage, options);
    _ = (try decoder.pumpNext(target.sink())) orelse return error.TestUnexpectedResult;
    _ = (try decoder.pumpNext(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(saved, decoder.checkpoint());

    options.checkpoint = decoder.checkpoint();
    try init(Z, verified, &decoder, source, &storage, options);
    const committed = decoder.snapshot();
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    var refused: Z.SourceSinkDecoder.FrameAdmissionFailure = .{
        .reason = error.OutputLimitExceeded,
        .frame_input_offset = SparseSource.third_offset,
        .window_size = null,
        .content_size = null,
        .dictionary_id = 0,
        .quota = .frames,
        .skippable_id = 15,
        .skippable_payload_len = 2,
    };
    try expectPaused(Z, &decoder, refused, saved);
    try t.expectEqual(SparseSource.third_offset + SparseSource.third.len, input.next_read);
    const reads = input.calls;

    // The rejected update must leave the payload limit and the pause intact.
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameAdmission(.{
        .max_frames = saved.skippable_frames - 1,
        .max_skippable_bytes = total,
    }));
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try expectPaused(Z, &decoder, refused, saved);
    try decoder.retryFrameAdmission(.{ .max_frames = 3 });
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    refused.quota = .skippable_bytes;
    try expectPaused(Z, &decoder, refused, saved);

    // A payload limit below the saved prefix also leaves the frame limit intact.
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameAdmission(.{
        .max_frames = saved.skippable_frames,
        .max_skippable_bytes = saved.skippable_bytes - 1,
    }));
    try expectPaused(Z, &decoder, refused, saved);
    try decoder.retryFrameAdmission(.{});
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    try expectPaused(Z, &decoder, refused, saved);
    try t.expectEqualDeep(committed, decoder.snapshot());
    try t.expectEqual(reads, input.calls);

    try decoder.retryFrameAdmission(.{ .max_skippable_bytes = total });
    const result = (try decoder.pumpNext(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(Z.SourceSinkDecoder.Result{
        .input_read = SparseSource.end - SparseSource.base,
        .output_written = 0,
        .next_input_offset = SparseSource.end,
        .next_output_offset = 0,
        .data_frames = 0,
        .skippable_frames = 3,
        .skippable_bytes = total,
    }, result);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{
        .compressed_offset = SparseSource.end,
        .skippable_frames = 3,
        .skippable_bytes = total,
    }, decoder.checkpoint());
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(?Z.SourceSinkDecoder.Result, null), try decoder.pumpNext(target.sink()));
    try t.expectEqualDeep(result, try decoder.pump(target.sink()));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
}

fn reservedDataFrame(comptime Z: type, comptime verified: bool) !void {
    const prefix = "p";
    const tail = "tail";
    const dictionary_id = 9;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, prefix.len);
    common.appendRawBlock(&fixture, prefix, true);
    const start = fixture.len;
    // Single segment with a one-byte dictionary ID and content size.
    fixture.appendSlice("\x28\xb5\x2f\xfd\x21");
    fixture.appendByte(dictionary_id);
    fixture.appendByte(tail.len);
    const body = fixture.len;
    common.appendRawBlock(&fixture, tail, true);

    var storage: Storage = .{};
    var output: [prefix.len + tail.len]u8 = @splat(0xa5);
    var target: TrackingSink = .{ .output = &output };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{.{ .offset = body, .len = fixture.len - body }},
    };
    var decoder: Z.SourceSinkDecoder = undefined;
    try init(Z, verified, &decoder, input.source(), &storage, .{
        .decode = .{ .max_frames = 1, .max_window_size = prefix.len },
        .retry_frame_admission_limits = true,
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = start,
        .decoded_len = prefix.len,
        .data_frames = 1,
    };
    var refused: Z.SourceSinkDecoder.FrameAdmissionFailure = .{
        .reason = error.OutputLimitExceeded,
        .frame_input_offset = start,
        .window_size = tail.len,
        .content_size = tail.len,
        .dictionary_id = dictionary_id,
        .quota = .frames,
        .skippable_id = null,
        .skippable_payload_len = null,
    };
    try expectPaused(Z, &decoder, refused, saved);
    try t.expectEqual(body, input.bytes_returned);
    const reads = input.calls;
    const writes = target.calls;
    input.forbidden = &.{.{ .offset = 0, .len = fixture.len }};

    try decoder.retryFrameAdmission(.{ .max_frames = 2 });
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    refused.quota = null;
    try expectPaused(Z, &decoder, refused, saved);
    // The retained frame already occupies the second slot.
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameAdmission(.{
        .max_frames = 1,
        .max_window_size = tail.len,
    }));
    try decoder.retryFrameAdmission(.{});
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    try expectPaused(Z, &decoder, refused, saved);

    try decoder.retryFrameAdmission(.{ .max_window_size = tail.len });
    try t.expectError(error.NeedDictionary, decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(?u32, dictionary_id), decoder.requiredDictionaryId());
    try decoder.setDictionary(Z.NativeDictionary.init(dictionary_id, "history"));
    try t.expectEqualDeep(saved, decoder.checkpoint());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, target.calls);
    try t.expectEqualStrings(prefix, output[0..prefix.len]);
    try t.expect(std.mem.allEqual(u8, output[prefix.len..], 0xa5));

    input.forbidden = &.{.{ .offset = 0, .len = body }};
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, 2), result.data_frames);
    try t.expectEqual(@as(Count, 0), result.skippable_frames);
    try t.expectEqual(@as(Count, fixture.len), result.input_read);
    try t.expectEqual(fixture.len, input.bytes_returned);
    try t.expectEqualStrings(prefix ++ tail, &output);
    try t.expect(!input.forbidden_read);
    try t.expect(decoder.frameAdmissionFailure() == null);
    const completed_reads = input.calls;
    const completed_writes = target.calls;
    try t.expectEqualDeep(result, try decoder.pump(target.sink()));
    try t.expectEqual(completed_reads, input.calls);
    try t.expectEqual(completed_writes, target.calls);
}

fn expectSticky(comptime Z: type, decoder: *Z.SourceSinkDecoder, input: *common.TrackingSource, target: *TrackingSink, reason: Z.SourceSinkDecoder.Error) !void {
    const reads = input.calls;
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectError(error.InvalidStreamState, decoder.retryFrameAdmission(.{ .max_frames = 1, .max_skippable_bytes = 3 }));
    try t.expectError(reason, decoder.pumpNext(target.sink()));
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{}, decoder.checkpoint());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
}

fn stickyFailures(comptime Z: type, comptime verified: bool) !void {
    const opt_in: Z.SourceSinkDecoder.Options = .{
        .decode = .{ .max_frames = 0, .max_skippable_bytes = 0 },
        .retry_frame_admission_limits = true,
    };
    var storage: Storage = .{};
    var target: TrackingSink = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    // A reserved descriptor bit fails before checking the frame quota.
    var corrupt: common.TrackingSource = .{ .bytes = "\x28\xb5\x2f\xfd\x28" };
    try init(Z, verified, &decoder, corrupt.source(), &storage, opt_in);
    try t.expectError(error.CorruptFrame, decoder.pump(target.sink()));
    try expectSticky(Z, &decoder, &corrupt, &target, error.CorruptFrame);

    // The bound source omits one byte of a declared three-byte payload.
    var truncated: common.TrackingSource = .{
        .bytes = "\x5f\x2a\x4d\x18\x03\x00\x00\x00ab",
        .forbidden = &.{.{ .offset = 8, .len = 2 }},
    };
    try init(Z, verified, &decoder, truncated.source(), &storage, .{ .decode = .{ .max_skippable_bytes = 0 } });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try expectSticky(Z, &decoder, &truncated, &target, error.OutputLimitExceeded);

    try init(Z, verified, &decoder, truncated.source(), &storage, opt_in);
    truncated.mode = .zero;
    try t.expectError(error.TruncatedFrame, decoder.pump(target.sink()));
    try t.expect(decoder.frameAdmissionFailure() == null);
    truncated.clearFault();
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expectEqual(.frames, decoder.frameAdmissionFailure().?.quota.?);
    const reads = truncated.calls;
    try decoder.retryFrameAdmission(.{ .max_frames = 1, .max_skippable_bytes = 3 });
    try t.expectError(error.TruncatedFrame, decoder.pump(target.sink()));
    try expectSticky(Z, &decoder, &truncated, &target, error.TruncatedFrame);
    try t.expectEqual(reads, truncated.calls);
    try t.expect(!truncated.forbidden_read);
}

pub fn contracts(comptime Z: type) !void {
    inline for (.{ false, true }) |verified| {
        try wideSkippableQuota(Z, verified);
        try reservedDataFrame(Z, verified);
        try stickyFailures(Z, verified);
    }
}
