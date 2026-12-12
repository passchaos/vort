//! Observation and retry contracts for source-backed skippable payloads.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const header_len = @import("../frame/skippable.zig").encoded_len;
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;
const Count = common.core.StreamCount;

const input_base: u64 = (1 << 32) + 17;
const output_base: u64 = input_base + 10;

const ShortSource = struct {
    const Fault = struct { offset: u64, mode: common.Mode };

    bytes: []const u8,
    next: u64 = input_base,
    calls: usize = 0,
    fault: ?Fault = null,

    fn source(self: *ShortSource) common.byte_source.Source {
        return .{
            .context = self,
            .len = input_base + self.bytes.len,
            .read_at = readAt,
            .max_read_size = 4,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *ShortSource = @ptrCast(@alignCast(raw));
        self.calls += 1;
        // Reject rereads of admitted headers and successfully delivered payload.
        if (offset != self.next) return error.SourceReadFailed;
        if (self.fault) |fault| {
            if (offset == fault.offset) {
                self.fault = null;
                switch (fault.mode) {
                    .fail => return error.SourceReadFailed,
                    .zero => return 0,
                    .excessive => return output.len + 1,
                    .normal => unreachable,
                }
            }
        }
        const local: usize = @intCast(offset - input_base);
        if (output.len == 0 or output.len > @min(4, self.bytes.len - local))
            return error.SourceReadFailed;
        const amount = @min(2, output.len);
        @memcpy(output[0..amount], self.bytes[local..][0..amount]);
        self.next += amount;
        return amount;
    }
};

const NoOutput = struct {
    calls: usize = 0,

    fn sink(self: *NoOutput) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(raw: *anyopaque, _: u64, _: []const u8) error{SinkWriteFailed}!usize {
        const self: *NoOutput = @ptrCast(@alignCast(raw));
        self.calls += 1;
        return error.SinkWriteFailed;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *NoOutput = @ptrCast(@alignCast(raw));
        self.calls += 1;
        return error.SinkWriteFailed;
    }
};

const Frame = struct { offset: u64, id: u4, payload: []const u8 };

fn Recorder(comptime Decoder: type) type {
    return struct {
        const Self = @This();

        expected: []const Frame,
        starts: usize = 0,
        bytes: usize = 0,
        failure: ?anyerror = null,

        fn observer(self: *Self) Decoder.SkippableObserver {
            return .{ .context = self, .on_event = onEvent };
        }

        fn onEvent(raw: ?*anyopaque, event: Decoder.SkippableObservation) void {
            const self: *Self = @ptrCast(@alignCast(raw.?));
            if (self.failure == null) self.record(event) catch |err| {
                self.failure = err;
            };
        }

        fn record(self: *Self, event: Decoder.SkippableObservation) !void {
            switch (event) {
                .start => |start| {
                    try t.expect(self.starts < self.expected.len);
                    if (self.starts != 0)
                        try t.expectEqual(self.expected[self.starts - 1].payload.len, self.bytes);
                    const frame = self.expected[self.starts];
                    try t.expectEqual(@as(Count, self.starts), start.skippable_index);
                    try t.expectEqual(frame.offset, start.frame_offset);
                    try t.expectEqual(frame.id, start.id);
                    try t.expectEqual(@as(u32, @intCast(frame.payload.len)), start.payload_len);
                    self.starts += 1;
                    self.bytes = 0;
                },
                .chunk => |chunk| {
                    try t.expect(self.starts != 0);
                    const frame = self.expected[self.starts - 1];
                    try t.expectEqual(@as(Count, self.starts - 1), chunk.skippable_index);
                    try t.expectEqual(frame.id, chunk.id);
                    try t.expectEqual(@as(u32, @intCast(self.bytes)), chunk.offset);
                    try t.expect(chunk.bytes.len != 0 and chunk.bytes.len <= frame.payload.len - self.bytes);
                    try t.expectEqualSlices(u8, frame.payload[self.bytes..][0..chunk.bytes.len], chunk.bytes);
                    self.bytes += chunk.bytes.len;
                },
            }
        }

        fn expect(self: *const Self, starts: usize, bytes: usize) !void {
            if (self.failure) |err| return err;
            try t.expectEqual(starts, self.starts);
            try t.expectEqual(bytes, self.bytes);
        }
    };
}

fn init(comptime Z: type, verified: bool, decoder: *Z.SourceSinkDecoder, input: common.byte_source.Source, staging: []u8, options: Z.SourceSinkDecoder.Options) !void {
    const workspace: Z.SourceFrameWorkspace = .{
        .history = &.{},
        .staging = staging,
        .literal_page = &.{},
        .sequence_page = &.{},
    };
    if (verified) return decoder.initVerified(input, workspace, &.{}, options);
    return decoder.init(input, workspace, options);
}

fn expectSnapshot(comptime Z: type, decoder: *const Z.SourceSinkDecoder, saved: Z.SourceStreamCheckpoint, read: ?u32) !void {
    try t.expectEqualDeep(saved, decoder.checkpoint());
    try t.expectEqualDeep(Z.SourceSinkDecoder.Snapshot{
        .next_input_offset = saved.compressed_offset,
        .next_output_offset = output_base,
        .output_written = 0,
        .complete_output_written = 0,
        .pending_output = 0,
        .data_frames = 0,
        .skippable_frames = saved.skippable_frames,
        .skippable_bytes = saved.skippable_bytes,
        .skippable_payload_read = read,
        .done = false,
    }, decoder.snapshot());
}

pub fn contracts(comptime Z: type) !void {
    for ([_]bool{ false, true }) |verified| {
        var staging: [3]u8 = undefined;
        try observationAndRetry(Z, verified, &staging);
        try observationAndRetry(Z, verified, &.{});
    }
}

fn observationAndRetry(comptime Z: type, verified: bool, staging: []u8) !void {
    const prefix = "old";
    const payload = "012345678";
    const accepted_bytes = prefix.len + payload.len;
    var fixture: common.Fixture = .{};
    _ = common.appendSkippable(&fixture, 13, prefix);
    const second = input_base + common.appendSkippable(&fixture, 5, payload);
    const empty = input_base + common.appendSkippable(&fixture, 15, "");
    const end = input_base + fixture.len;
    const expected = [_]Frame{
        .{ .id = 13, .offset = input_base, .payload = prefix },
        .{ .id = 5, .offset = second, .payload = payload },
        .{ .id = 15, .offset = empty, .payload = "" },
    };
    var log: Recorder(Z.SourceSinkDecoder) = .{ .expected = &expected };
    var target: NoOutput = .{};
    const sink = target.sink();
    var input: ShortSource = .{ .bytes = fixture.bytes() };
    var decoder: Z.SourceSinkDecoder = undefined;
    var options: Z.SourceSinkDecoder.Options = .{
        .input_offset = input_base,
        .output_offset = output_base,
        .skippable_observer = log.observer(),
    };
    try init(Z, verified, &decoder, input.source(), staging, options);
    input.fault = .{ .offset = input_base + header_len, .mode = .fail };
    try t.expectError(error.SourceReadFailed, decoder.pumpNext(sink));
    try t.expectEqual(@as(?ShortSource.Fault, null), input.fault);
    try expectSnapshot(Z, &decoder, .{ .compressed_offset = input_base }, 0);
    try log.expect(1, 0);

    if (verified) {
        try t.expect((try decoder.pumpNext(sink)) != null);
    } else {
        const next = (try decoder.pumpNextBlock(sink)) orelse return error.TestUnexpectedResult;
        try t.expect(next == .element);
    }
    const saved = decoder.checkpoint();
    try t.expectEqual(second, saved.compressed_offset);
    try t.expectEqual(@as(Count, 1), saved.skippable_frames);
    try t.expectEqual(@as(Count, prefix.len), saved.skippable_bytes);
    try expectSnapshot(Z, &decoder, saved, null);
    try log.expect(1, prefix.len);

    options.checkpoint = saved;
    options.retry_frame_admission_limits = true;
    options.decode.max_frames = 1;
    options.decode.max_skippable_bytes = accepted_bytes - 1;
    try init(Z, verified, &decoder, input.source(), staging, options);
    const payload_start = second + header_len;

    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(sink));
    try t.expectEqual(.frames, decoder.frameAdmissionFailure().?.quota.?);
    try t.expectEqual(payload_start, input.next);
    try expectSnapshot(Z, &decoder, saved, null);
    try log.expect(1, prefix.len);

    const admitted_header_reads = input.calls;
    try decoder.retryFrameAdmission(.{ .max_frames = 3 });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(sink));
    try t.expectEqual(.skippable_bytes, decoder.frameAdmissionFailure().?.quota.?);
    try t.expectEqual(admitted_header_reads, input.calls);
    try expectSnapshot(Z, &decoder, saved, null);
    try log.expect(1, prefix.len);

    try decoder.retryFrameAdmission(.{ .max_skippable_bytes = accepted_bytes });
    const cases = [_]struct { mode: common.Mode, err: anyerror }{
        .{ .mode = .fail, .err = error.SourceReadFailed },
        .{ .mode = .zero, .err = error.TruncatedFrame },
        .{ .mode = .excessive, .err = error.SourceReadFailed },
    };
    for (cases, 1..) |fault, i| {
        const read = i * 2;
        input.fault = .{ .offset = payload_start + read, .mode = fault.mode };
        try t.expectError(fault.err, decoder.pumpNext(sink));
        try t.expectEqual(@as(?ShortSource.Fault, null), input.fault);
        try t.expectEqual(payload_start + read, input.next);
        try expectSnapshot(Z, &decoder, saved, @intCast(read));
        try log.expect(2, read);
    }

    const second_result = (try decoder.pumpNext(sink)) orelse return error.TestUnexpectedResult;
    try t.expectEqual(empty, second_result.next_input_offset);
    try t.expectEqual(@as(Count, 2), second_result.skippable_frames);
    try t.expectEqual(@as(Count, accepted_bytes), second_result.skippable_bytes);
    try t.expectEqual(@as(?u32, null), decoder.snapshot().skippable_payload_read);
    try log.expect(2, payload.len);

    const completed = try decoder.pump(sink);
    try t.expectEqualDeep(Z.SourceSinkDecoder.Result{
        .input_read = fixture.len,
        .output_written = 0,
        .next_input_offset = end,
        .next_output_offset = output_base,
        .data_frames = 0,
        .skippable_frames = 3,
        .skippable_bytes = accepted_bytes,
    }, completed);
    try t.expect(decoder.snapshot().done);
    try t.expectEqual(@as(?u32, null), decoder.snapshot().skippable_payload_read);
    try t.expectEqual(end, input.next);
    const completed_reads = input.calls;
    try t.expectEqualDeep(completed, try decoder.pump(sink));
    try t.expectEqual(completed_reads, input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
    try log.expect(3, 0);
}
