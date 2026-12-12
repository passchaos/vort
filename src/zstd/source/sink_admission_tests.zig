//! Retry limits and workspace admission for a source-backed sink decoder.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const legacy_decoder = @import("../legacy/decoder.zig");
const legacy_support = @import("../legacy/test_support.zig");
const legacy_v07 = @import("../legacy/v07_tests.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

const TrackingSink = struct {
    output: []u8,
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or input.len > self.output.len - self.written)
            return error.SinkWriteFailed;
        const accepted = @min(input.len, 2);
        @memcpy(self.output[self.written..][0..accepted], input[0..accepted]);
        self.written += accepted;
        return accepted;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn Storage(comptime size: usize) type {
    return struct {
        history: [size]u8 = undefined,
        staging: [size]u8 = undefined,
        literal_page: [17]u8 = undefined,
        sequence_page: [17]u8 = undefined,

        fn workspace(self: *@This(), comptime Z: type) Z.SourceFrameWorkspace {
            return .{
                .history = &self.history,
                .staging = &self.staging,
                .literal_page = &self.literal_page,
                .sequence_page = &self.sequence_page,
            };
        }
    };
}

fn span(start: usize, end: usize) common.Span {
    return .{ .offset = start, .len = end - start };
}

fn expectAdmission(decoder: anytype, reason: anyerror, offset: u64, window: ?u64, size: ?u64, dictionary_id: u32) !void {
    const admission = decoder.frameAdmissionFailure() orelse return error.TestUnexpectedResult;
    try t.expectEqual(reason, @as(anyerror, admission.reason));
    try t.expectEqual(offset, admission.frame_input_offset);
    try t.expectEqual(window, admission.window_size);
    try t.expectEqual(size, admission.content_size);
    try t.expectEqual(dictionary_id, admission.dictionary_id);
}

fn resumeWithDictionaryAndWorkspace(comptime Z: type) !void {
    const prefix = "start";
    const skipped = "skip";
    const tail = "next frame";
    const dictionary_id = 7;
    const dictionary_content = "dictionary";
    const input_base = 13;
    const output_base = 47;
    var fixture: common.Fixture = .{};
    fixture.appendRepeat(canary, input_base);
    common.appendDataHeader(&fixture, 0x20, null, prefix.len);
    common.appendRawBlock(&fixture, prefix, true);
    _ = common.appendSkippable(&fixture, 3, skipped);
    const frame_start = fixture.len;
    // Single segment, one-byte dictionary ID, one-byte content size.
    fixture.appendSlice("\x28\xb5\x2f\xfd\x21");
    fixture.appendByte(dictionary_id);
    fixture.appendByte(tail.len);
    const body = fixture.len;
    common.appendRawBlock(&fixture, tail, true);

    var output: [prefix.len + tail.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .base = output_base };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{ span(0, input_base), span(frame_start - skipped.len, frame_start), span(body, fixture.len) },
    };
    var original: Storage(tail.len) = .{};
    var replacement: Storage(tail.len + dictionary_content.len) = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), original.workspace(Z), .{
        .input_offset = input_base,
        .output_offset = output_base,
        .retry_frame_admission_limits = true,
        .decode = .{ .max_window_size = tail.len - 1 },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectAdmission(&decoder, error.OutputLimitExceeded, frame_start, tail.len, tail.len, dictionary_id);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    const committed: Z.SourceSinkDecoder.Snapshot = .{
        .next_input_offset = frame_start,
        .next_output_offset = output_base + prefix.len,
        .output_written = prefix.len,
        .complete_output_written = prefix.len,
        .pending_output = 0,
        .data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = skipped.len,
        .done = false,
    };
    try t.expectEqualDeep(committed, decoder.snapshot());
    const checkpoint = decoder.checkpoint();
    const reads = input.calls;
    const writes = target.calls;
    input.forbidden = &.{span(0, fixture.len)};

    try t.expectError(error.InvalidBlockPlan, decoder.retryFrameAdmission(.{
        .max_window_size = tail.len,
        .max_block_size = 0,
    }));
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameAdmission(.{ .total_decoded_max = prefix.len - 1 }));
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNextBlock(target.sink()));
    try expectAdmission(&decoder, error.OutputLimitExceeded, frame_start, tail.len, tail.len, dictionary_id);

    // Keeping the old window on an empty retry also checks that the invalid
    // update did not apply its otherwise-valid window change.
    try decoder.retryFrameAdmission(.{});
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    try decoder.retryFrameAdmission(.{ .max_window_size = tail.len });
    try t.expectError(error.NeedDictionary, decoder.pumpNext(target.sink()));
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(?u32, dictionary_id), decoder.requiredDictionaryId());
    try t.expectError(error.DictionaryMismatch, decoder.setDictionary(Z.NativeDictionary.init(8, dictionary_content)));
    try decoder.setDictionary(Z.NativeDictionary.init(dictionary_id, dictionary_content));
    try t.expectError(error.OutputTooSmall, decoder.pumpNextBlock(target.sink()));
    try expectAdmission(&decoder, error.OutputTooSmall, frame_start, tail.len, tail.len, dictionary_id);

    var aliased = replacement.workspace(Z);
    aliased.staging = aliased.history;
    try t.expectError(error.InvalidBlockPlan, decoder.retryFrameAdmissionWithWorkspace(.{ .max_window_size = 0 }, aliased));
    try t.expectError(error.OutputTooSmall, decoder.pumpNext(target.sink()));
    try expectAdmission(&decoder, error.OutputTooSmall, frame_start, tail.len, tail.len, dictionary_id);
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expectEqualDeep(committed, decoder.snapshot());
    try t.expectEqualStrings(prefix, output[0..prefix.len]);
    try t.expect(std.mem.allEqual(u8, output[prefix.len..], canary));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, target.calls);

    input.forbidden = &.{span(0, body)};
    try decoder.retryFrameAdmissionWithWorkspace(.{}, replacement.workspace(Z));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, target.calls);
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(Count, fixture.len - input_base), result.input_read);
    try t.expectEqual(@as(u64, fixture.len), result.next_input_offset);
    try t.expectEqual(@as(u64, output_base + prefix.len + tail.len), result.next_output_offset);
    try t.expectEqual(@as(Count, prefix.len + tail.len), result.output_written);
    try t.expectEqual(@as(Count, 2), result.data_frames);
    try t.expectEqual(@as(Count, 1), result.skippable_frames);
    try t.expectEqualStrings(prefix ++ tail, output[0 .. output.len - 1]);
    try t.expectEqual(canary, output[output.len - 1]);
}

fn verifiedScratch(comptime Z: type) !void {
    const plain = "verified";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    const body = fixture.len;
    common.appendRawBlock(&fixture, plain, true);
    common.appendChecksum(&fixture, plain);

    var storage: Storage(plain.len) = .{};
    var scratch: [plain.len]u8 = @splat(canary);
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(body, fixture.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), storage.workspace(Z), scratch[0 .. plain.len - 1], .{
        .retry_frame_admission_limits = true,
        .decode = .{ .frame_decoded_max = plain.len - 1, .total_decoded_max = plain.len - 1 },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try expectAdmission(&decoder, error.OutputLimitExceeded, 0, plain.len, plain.len, 0);
    try t.expectEqual(@as(?Count, null), decoder.requiredFrameScratchLen());
    const reads = input.calls;
    input.forbidden = &.{span(0, fixture.len)};
    try decoder.retryFrameAdmission(.{ .frame_decoded_max = plain.len });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try decoder.retryFrameAdmission(.{ .total_decoded_max = plain.len });
    try t.expectError(error.OutputTooSmall, decoder.pump(target.sink()));
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(?Count, plain.len), decoder.requiredFrameScratchLen());
    try t.expectError(error.InvalidStreamState, decoder.retryFrameAdmission(.{}));
    try t.expectEqual(@as(usize, 0), target.calls);

    try decoder.replaceFrameScratch(&scratch);
    try t.expectEqual(reads, input.calls);
    try t.expect(std.mem.allEqual(u8, &output, canary));
    input.forbidden = &.{span(0, body)};
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?Count, null), decoder.requiredFrameScratchLen());
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqualStrings(plain, &output);
}

fn stickyLimits(comptime Z: type) !void {
    const first = "one";
    const second = "larger";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, first.len + second.len);
    common.appendRawBlock(&fixture, first, false);
    common.appendRawBlock(&fixture, second, true);

    var storage: Storage(first.len + second.len) = .{};
    var decoder: Z.SourceSinkDecoder = undefined;
    // The default uses a sticky header limit. Stream and block limits stay
    // sticky with retry enabled, including after partial frame delivery.
    for ([_]Z.SourceSinkDecoder.Options{
        .{ .decode = .{ .max_window_size = first.len } },
        .{ .retry_frame_admission_limits = true, .decode = .{ .max_frames = 0 } },
        .{ .retry_frame_admission_limits = true, .decode = .{ .max_block_size = first.len } },
    }, [_]usize{ 0, 0, first.len }) |options, written| {
        var output: [first.len + second.len]u8 = @splat(canary);
        var target: TrackingSink = .{ .output = &output };
        var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
        try decoder.init(input.source(), storage.workspace(Z), options);
        try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
        try t.expectEqual(written, target.written);
        try t.expectEqualStrings(first[0..written], output[0..written]);
        try t.expect(std.mem.allEqual(u8, output[written..], canary));
        try t.expect(decoder.frameAdmissionFailure() == null);
        const failed = decoder.snapshot();
        try t.expectEqual(@as(Count, written), failed.output_written);
        try t.expectEqual(@as(Count, 0), failed.complete_output_written);
        const reads = input.calls;
        const writes = target.calls;
        try t.expectError(error.InvalidStreamState, decoder.retryFrameAdmission(.{
            .max_window_size = first.len + second.len,
            .max_block_size = second.len,
        }));
        try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
        try t.expectEqualDeep(failed, decoder.snapshot());
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, target.calls);
    }
}

fn legacyWorkspace(comptime Z: type) !void {
    const fixture = legacy_v07.fixtures[0];
    const wire = try legacy_support.decodeHex(fixture.name ++ ".frame.hex");
    defer t.allocator.free(wire);
    const header = try legacy_decoder.frameHeader(wire);
    const block_limit = 256;
    var storage: Storage(block_limit + 3) = .{};
    var workspace = storage.workspace(Z);
    var output: [fixture.output_len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var input: common.TrackingSource = .{ .bytes = wire, .forbidden = &.{span(header.size, wire.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), workspace, .{
        .retry_frame_admission_limits = true,
        .decode = .{ .max_block_size = block_limit },
    });
    try t.expectError(error.OutputTooSmall, decoder.pump(target.sink()));
    try expectAdmission(&decoder, error.OutputTooSmall, 0, header.window_size, header.content_size, header.dictionary_id);
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(usize, 0), target.calls);

    const reads = input.calls;
    input.forbidden = &.{span(0, header.size)};
    workspace.legacy = try t.allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
    defer t.allocator.free(workspace.legacy);
    workspace.staging = workspace.staging[0 .. block_limit / 2 + 3];
    try decoder.retryFrameAdmissionWithWorkspace(.{ .max_block_size = block_limit / 2 }, workspace);
    try t.expectEqual(reads, input.calls);
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqual(@as(Count, fixture.output_len), result.output_written);
    try legacy_support.expectHash(fixture.output_hash, &output);
}

pub fn contracts(comptime Z: type) !void {
    try resumeWithDictionaryAndWorkspace(Z);
    try verifiedScratch(Z);
    try stickyLimits(Z);
    try legacyWorkspace(Z);
}
