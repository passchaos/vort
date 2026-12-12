//! Structurally skipping an admitted source-to-sink frame at its cached header.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const legacy = @import("../legacy/test_support.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

const Storage = struct {
    history: [32]u8 = undefined,
    staging: [32]u8 = undefined,
    literal: [17]u8 = undefined,
    sequence: [17]u8 = undefined,
    scratch: [32]u8 = @splat(canary),

    fn workspace(self: *Storage, comptime Z: type) Z.SourceFrameWorkspace {
        return .{
            .history = &self.history,
            .staging = &self.staging,
            .literal_page = &self.literal,
            .sequence_page = &self.sequence,
        };
    }

    fn init(self: *Storage, comptime Z: type, comptime verified: bool, decoder: *Z.SourceSinkDecoder, source: Z.ByteSource, options: Z.SourceSinkDecoder.Options) !void {
        if (verified) return decoder.initVerified(source, self.workspace(Z), &self.scratch, options);
        return decoder.init(source, self.workspace(Z), options);
    }
};

const TrackingSink = struct {
    output: []u8,
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    stop_at: ?usize = null,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        const stop = self.stop_at orelse self.output.len;
        if (offset != self.base + self.written or self.written >= stop) return error.SinkWriteFailed;
        const amount = @min(bytes.len, stop - self.written);
        @memcpy(self.output[self.written..][0..amount], bytes[0..amount]);
        self.written += amount;
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn span(start: usize, end: usize) common.Span {
    return .{ .offset = start, .len = end - start };
}

fn rejectSkip(comptime Z: type, decoder: *Z.SourceSinkDecoder, input: *const common.TrackingSource) !void {
    const snapshot = decoder.snapshot();
    const checkpoint = decoder.checkpoint();
    const reads = input.calls;
    try t.expectError(error.InvalidStreamState, decoder.skipPendingData());
    try t.expectEqual(reads, input.calls);
    try t.expectEqualDeep(snapshot, decoder.snapshot());
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
}

fn dictionaryFrameAndCheckpoint(comptime Z: type, comptime verified: bool) !void {
    const first = "first";
    const discarded = "discard this text";
    const repeats = 7;
    const marker = "metadata";
    const tail = "tail";
    const dictionary_id = 17;
    const output_base: u64 = (1 << 40) + 19;

    var fixture: common.Fixture = .{};
    fixture.appendSlice("outside input");
    const start = fixture.len;
    common.appendDataHeader(&fixture, 0x20, null, first.len);
    common.appendRawBlock(&fixture, first, true);
    const skip_start = fixture.len;
    fixture.appendSlice(&.{ 0x28, 0xb5, 0x2f, 0xfd, 0x25, dictionary_id, discarded.len + repeats });
    const raw_header = fixture.len;
    common.appendRawBlock(&fixture, discarded, false);
    const rle_header = fixture.len;
    common.appendRleBlock(&fixture, 'z', repeats, true);
    // A checksum footer needs to fit in the range even though its value is unused.
    fixture.appendLittle(0, 4);
    const skip_end = fixture.len;
    _ = common.appendSkippable(&fixture, 5, marker);
    const tail_start = fixture.len;
    common.appendDataHeader(&fixture, 0x24, null, tail.len);
    const tail_body = fixture.len;
    common.appendRawBlock(&fixture, tail, true);
    common.appendChecksum(&fixture, tail);
    const end = fixture.len;
    fixture.appendSlice("outside suffix");

    const options: Z.SourceSinkDecoder.Options = .{
        .input_offset = start,
        .input_len = end - start,
        .output_offset = output_base,
        .retry_frame_admission_limits = true,
        .decode = .{
            .max_frames = 3,
            .max_skippable_bytes = marker.len,
            .max_block_size = first.len,
            .total_decoded_max = first.len + tail.len,
        },
    };
    var output: [first.len + tail.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .base = output_base };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{ span(0, start), span(skip_start, fixture.len) },
    };
    var storage: Storage = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    try storage.init(Z, verified, &decoder, input.source(), options);
    try rejectSkip(Z, &decoder, &input);
    const initial = (try decoder.pumpNext(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(u64, skip_start), initial.next_input_offset);
    try t.expectEqual(@as(Count, 1), initial.data_frames);
    try t.expectEqual(@as(Count, 0), initial.skipped_data_frames);
    try t.expectEqualStrings(first, output[0..first.len]);

    input.forbidden = &.{ span(0, skip_start), span(raw_header, fixture.len) };
    try t.expectError(error.NeedDictionary, decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(?u32, dictionary_id), decoder.requiredDictionaryId());
    const paused = decoder.snapshot();
    const before_skip = decoder.checkpoint();
    const writes = target.calls;

    input.forbidden = &.{
        span(0, raw_header),
        span(raw_header + 3, rle_header),
        span(rle_header + 3, fixture.len),
    };
    input.mode = .fail;
    input.fault_call = input.calls + 2;
    try t.expectError(error.SourceReadFailed, decoder.skipPendingData());
    try t.expectEqualDeep(paused, decoder.snapshot());
    try t.expectEqualDeep(before_skip, decoder.checkpoint());
    try t.expectEqual(@as(?u32, dictionary_id), decoder.requiredDictionaryId());
    input.clearFault();
    const bytes_before = input.bytes_returned;
    const info = try decoder.skipPendingData();
    try t.expectEqual(@as(Count, discarded.len + repeats), info.decoded_size.?);
    try t.expectEqual(@as(u32, dictionary_id), info.dictionary_id);
    try t.expect(info.has_checksum);
    try t.expectEqual(@as(u64, skip_end), info.frame_end_offset);
    // On retry the scanner may keep or reread a successful block header.
    const bytes_read = input.bytes_returned - bytes_before;
    try t.expect(bytes_read == 3 or bytes_read == 6);
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    var skipped = paused;
    skipped.next_input_offset = skip_end;
    skipped.skipped_data_frames = 1;
    try t.expectEqualDeep(skipped, decoder.snapshot());
    try rejectSkip(Z, &decoder, &input);
    try t.expectEqual(writes, target.calls);
    try t.expect(std.mem.allEqual(u8, output[first.len..], canary));

    input.forbidden = &.{ span(0, skip_end), span(tail_start - marker.len, fixture.len) };
    const skippable = (try decoder.pumpNext(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(Count, 1), skippable.skipped_data_frames);
    try t.expectEqual(@as(Count, 1), skippable.data_frames);
    try t.expectEqual(@as(Count, 1), skippable.skippable_frames);
    try t.expectEqual(writes, target.calls);
    const checkpoint: Z.SourceStreamCheckpoint = .{
        .compressed_offset = tail_start,
        .decoded_len = first.len,
        .data_frames = 1,
        .skipped_data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = marker.len,
    };
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());

    var restart = options;
    restart.checkpoint = checkpoint;
    restart.decode.max_frames = 2;
    var resumed_storage: Storage = .{};
    var resumed: Z.SourceSinkDecoder = undefined;
    input.forbidden = &.{span(0, fixture.len)};
    const reads = input.calls;
    try t.expectError(error.OutputLimitExceeded, resumed_storage.init(Z, verified, &resumed, input.source(), restart));
    try t.expectEqual(reads, input.calls);
    restart.decode.max_frames = 3;
    try resumed_storage.init(Z, verified, &resumed, input.source(), restart);
    try t.expectEqual(reads, input.calls);
    try t.expectEqualDeep(checkpoint, resumed.checkpoint());

    input.forbidden = &.{ span(0, tail_start), span(tail_body, fixture.len) };
    try t.expectError(error.OutputLimitExceeded, resumed.pumpNext(target.sink()));
    try t.expectEqual(.frames, resumed.frameAdmissionFailure().?.quota.?);
    try rejectSkip(Z, &resumed, &input);
    try t.expectEqualDeep(checkpoint, resumed.checkpoint());
    try t.expectEqual(writes, target.calls);
    try resumed.retryFrameAdmission(.{ .max_frames = 4 });

    input.forbidden = &.{ span(0, tail_body), span(end, fixture.len) };
    const result = try resumed.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqualDeep(Z.SourceSinkDecoder.Result{
        .input_read = end - start,
        .output_written = first.len + tail.len,
        .next_input_offset = end,
        .next_output_offset = output_base + first.len + tail.len,
        .data_frames = 2,
        .skipped_data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = marker.len,
    }, result);
    try t.expectEqualStrings(first ++ tail, output[0 .. output.len - 1]);
    try t.expectEqual(canary, output[output.len - 1]);
    try t.expect(resumed.snapshot().done);
    try rejectSkip(Z, &resumed, &input);

    try resumeIntoWithProgress(Z, &input, resumed_storage.workspace(Z), checkpoint, resumed.checkpoint(), tail_body, tail, options.decode);
}

fn resumeIntoWithProgress(
    comptime Z: type,
    input: *common.TrackingSource,
    workspace: Z.SourceFrameWorkspace,
    start: Z.SourceStreamCheckpoint,
    end: Z.SourceStreamCheckpoint,
    tail_body: usize,
    comptime tail: []const u8,
    decode: Z.SourceStreamDecodeOptions,
) !void {
    var source = input.source();
    source.len = end.compressed_offset;
    var output: [tail.len + 1]u8 = @splat(canary);
    input.forbidden = &.{ span(0, @intCast(start.compressed_offset)), span(tail_body, input.bytes.len) };
    var limited = decode;
    limited.max_frames = 3;
    const failure = Z.decodeSourceStreamIntoWithProgress(source, &output, workspace, limited, start);
    try t.expect(failure == .failed);
    try t.expectEqual(error.OutputLimitExceeded, failure.failed.err);
    try t.expectEqualDeep(Z.SourceStreamProgress{ .checkpoint = start }, failure.failed.progress);
    try t.expect(std.mem.allEqual(u8, &output, canary));
    try t.expect(!input.forbidden_read);

    input.forbidden = &.{span(0, @intCast(start.compressed_offset))};
    limited.max_frames = 4;
    const success = Z.decodeSourceStreamIntoWithProgress(source, &output, workspace, limited, start);
    try t.expect(success == .complete);
    try t.expectEqualDeep(Z.SourceStreamProgress{
        .checkpoint = end,
        .output_written = tail.len,
        .complete_output_written = tail.len,
    }, success.complete);
    try t.expect(!input.forbidden_read);
    try t.expectEqualStrings(tail, output[0..tail.len]);
    try t.expectEqual(canary, output[tail.len]);
}

fn rejectAfterPublication(comptime Z: type, comptime verified: bool) !void {
    const plain = "abcd" ++ "ef";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, plain.len);
    common.appendRawBlock(&fixture, plain[0..4], false);
    const second = fixture.len;
    common.appendRawBlock(&fixture, plain[4..], true);

    var storage: Storage = .{};
    var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .stop_at = 2 };
    var decoder: Z.SourceSinkDecoder = undefined;
    try storage.init(Z, verified, &decoder, input.source(), .{});
    try t.expectError(error.SinkWriteFailed, decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(Count, 2), decoder.snapshot().output_written);
    try t.expectEqual(@as(Count, 0), decoder.checkpoint().decoded_len);
    try t.expectEqualStrings(plain[0..2], output[0..2]);
    try t.expect(std.mem.allEqual(u8, output[2..], canary));

    input.forbidden = &.{span(0, if (verified) fixture.len else second)};
    try rejectSkip(Z, &decoder, &input);
    target.stop_at = null;
    const decoded = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(Count, 1), decoded.data_frames);
    try t.expectEqual(@as(Count, 0), decoded.skipped_data_frames);
    try t.expectEqualStrings(plain, &output);
}

const Admission = enum { window, workspace, scratch };

fn skipAdmission(comptime Z: type, comptime admission: Admission) !void {
    const discarded = "larger frame";
    const tail = "tail";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, discarded.len);
    const body = fixture.len;
    common.appendRawBlock(&fixture, discarded, true);
    const next = fixture.len;
    common.appendDataHeader(&fixture, 0x20, null, tail.len);
    common.appendRawBlock(&fixture, tail, true);

    var storage: Storage = .{};
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(body, fixture.len)} };
    var output: [tail.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var decoder: Z.SourceSinkDecoder = undefined;
    var workspace = storage.workspace(Z);
    var options: Z.SourceSinkDecoder.Options = .{ .retry_frame_admission_limits = true };
    switch (admission) {
        .window => options.decode.max_window_size = tail.len,
        .workspace => workspace.history = workspace.history[0..tail.len],
        .scratch => {},
    }
    if (admission == .scratch) {
        try decoder.initVerified(input.source(), workspace, storage.scratch[0..tail.len], options);
    } else {
        try decoder.init(input.source(), workspace, options);
    }
    const expected = if (admission == .window) error.OutputLimitExceeded else error.OutputTooSmall;
    if (admission == .scratch) {
        try t.expectError(expected, decoder.pumpNext(target.sink()));
        try t.expectEqual(@as(?Count, discarded.len), decoder.requiredFrameScratchLen());
    } else {
        try t.expectError(expected, decoder.pumpNextBlock(target.sink()));
        try t.expectEqual(expected, decoder.frameAdmissionFailure().?.reason);
    }
    input.forbidden = &.{ span(0, body), span(body + 3, fixture.len) };
    const info = try decoder.skipPendingData();
    try t.expectEqual(@as(u64, next), info.frame_end_offset);
    try t.expectEqual(@as(?Count, null), decoder.requiredFrameScratchLen());
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expect(std.mem.allEqual(u8, &storage.scratch, canary));

    input.forbidden = &.{span(0, next)};
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(Count, 1), result.skipped_data_frames);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqualStrings(tail, &output);
}

fn skipLegacy(comptime Z: type) !void {
    const wire = try legacy.decodeHex("legacy-v07-single-stream-checksum.frame.hex");
    defer legacy.allocator.free(wire);
    const tail = "tail";
    const header_end = 6;
    const end_marker = wire.len - 3;
    var fixture: common.Fixture = .{};
    fixture.appendSlice(wire);
    common.appendDataHeader(&fixture, 0x20, null, tail.len);
    common.appendRawBlock(&fixture, tail, true);

    var storage: Storage = .{};
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(header_end, fixture.len)} };
    var output: [tail.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var decoder: Z.SourceSinkDecoder = undefined;
    try storage.init(Z, false, &decoder, input.source(), .{
        .retry_frame_admission_limits = true,
        .decode = .{ .frame_decoded_max = tail.len },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(?u64, 100), decoder.frameAdmissionFailure().?.content_size);
    input.forbidden = &.{ span(0, header_end), span(header_end + 3, end_marker), span(wire.len, fixture.len) };
    const info = try decoder.skipPendingData();
    try t.expectEqual(.v07, info.legacy_version.?);
    try t.expectEqual(@as(?Count, 100), info.decoded_size);
    try t.expectEqual(@as(u64, wire.len), info.frame_end_offset);
    try t.expectEqual(@as(usize, 0), target.calls);
    input.forbidden = &.{span(0, wire.len)};
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(Count, 1), result.skipped_data_frames);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqualStrings(tail, &output);
}

fn truncatedFooter(comptime Z: type) !void {
    var fixture: common.Fixture = .{};
    fixture.appendSlice(&.{ 0x28, 0xb5, 0x2f, 0xfd, 0x25, 17, 1 });
    const body = fixture.len;
    common.appendRawBlock(&fixture, "x", true);
    fixture.appendLittle(0, 3);
    var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
    var storage: Storage = .{};
    var output: [1]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var decoder: Z.SourceSinkDecoder = undefined;
    try storage.init(Z, false, &decoder, input.source(), .{});
    try t.expectError(error.NeedDictionary, decoder.pumpNext(target.sink()));
    const snapshot = decoder.snapshot();
    const checkpoint = decoder.checkpoint();
    input.forbidden = &.{ span(0, body), span(body + 3, fixture.len) };
    try t.expectError(error.TruncatedFrame, decoder.skipPendingData());
    try t.expectEqualDeep(snapshot, decoder.snapshot());
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expectEqual(@as(?u32, 17), decoder.requiredDictionaryId());
    try t.expectError(error.NeedDictionary, decoder.pumpNext(target.sink()));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(usize, 0), target.calls);
}

pub fn contracts(comptime Z: type) !void {
    inline for (.{ false, true }) |verified| {
        try dictionaryFrameAndCheckpoint(Z, verified);
        try rejectAfterPublication(Z, verified);
    }
    inline for (.{ Admission.window, Admission.workspace, Admission.scratch }) |admission| {
        try skipAdmission(Z, admission);
    }
    try skipLegacy(Z);
    try truncatedFooter(Z);
}
