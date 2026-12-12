//! Source-to-sink output limits at a retained decoded block.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

const Storage = struct {
    history: [4096]u8 = undefined,
    staging: [4096]u8 = undefined,
    literal: [17]u8 = undefined,
    sequence: [17]u8 = undefined,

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
    bytes: []u8,
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    stop_after: ?usize = null,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 64 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or self.written == self.stop_after or
            bytes.len > self.bytes.len - self.written) return error.SinkWriteFailed;
        const accepted = @min(bytes.len, (self.stop_after orelse self.bytes.len) - self.written, 17);
        @memcpy(self.bytes[self.written..][0..accepted], bytes[0..accepted]);
        self.written += accepted;
        return accepted;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn span(start: usize, end: usize) common.Span {
    return .{ .offset = start, .len = end - start };
}

fn rawBlocks(comptime Z: type, comptime magicless: bool) !void {
    const first = "abc";
    const plain = first ++ "defghi";
    const prior: Count = (1 << 32) + 31;
    const base: u64 = (1 << 40) + 7;
    var fixture: common.Fixture = .{};
    fixture.appendByte(canary);
    const start = fixture.len;
    if (magicless) common.appendMagiclessHeader(&fixture, 0x04, 0, null) else common.appendDataHeader(&fixture, 0x04, 0, null);
    common.appendRawBlock(&fixture, first, false);
    const blocked = fixture.len;
    common.appendRawBlock(&fixture, plain[first.len..], true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);

    var storage: Storage = .{};
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output, .base = base + prior };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{ span(0, start), span(blocked, fixture.len) } };
    var decoder: Z.SourceSinkDecoder = undefined;
    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = start,
        .decoded_len = prior,
        .data_frames = 1,
        .format = if (magicless) .magicless else .standard,
    };
    try decoder.init(input.source(), storage.workspace(Z), .{
        .output_offset = base,
        .checkpoint = saved,
        .retry_frame_output_limits = true,
        .decode = .{ .frame_decoded_max = first.len, .total_decoded_max = prior + first.len, .format = saved.format },
    });
    const first_event = (try decoder.pumpNextBlock(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(Z.SourceSinkDecoder.BlockResult{ .block = .{
        .frame_input_offset = start,
        .next_input_offset = blocked,
        .frame_output_written = first.len,
        .next_output_offset = base + prior + first.len,
        .block_output_written = first.len,
        .block_count = 1,
        .last_block = false,
    } }, first_event);

    input.forbidden = &.{ span(0, blocked), span(footer, fixture.len) };
    input.mode = .fail;
    try t.expectError(error.SourceReadFailed, decoder.pumpNext(target.sink()));
    try t.expect(decoder.frameOutputFailure() == null);
    input.clearFault();
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNext(target.sink()));
    const needed: Z.SourceSinkDecoder.FrameOutputFailure = .{
        .frame_input_offset = start,
        .block_input_offset = blocked,
        .block_output_len = plain.len - first.len,
        .frame_decoded_len = plain.len,
        .total_decoded_len = prior + plain.len,
    };
    try t.expectEqualDeep(needed, decoder.frameOutputFailure().?);
    try t.expect(decoder.frameAdmissionFailure() == null);
    try t.expectEqualDeep(saved, decoder.checkpoint());
    const paused = decoder.snapshot();
    try t.expectEqual(@as(Count, prior + first.len), paused.output_written);
    try t.expectEqual(@as(usize, 0), paused.pending_output);
    try t.expectEqualStrings(first, output[0..first.len]);
    try t.expect(std.mem.allEqual(u8, output[first.len..], canary));
    const reads = input.calls;
    const writes = target.calls;
    input.forbidden = &.{span(0, fixture.len)};
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameOutput(.{ .frame_decoded_max = plain.len }));
    try t.expectError(error.OutputLimitExceeded, decoder.retryFrameOutput(.{ .total_decoded_max = prior + plain.len }));
    try t.expectError(error.InvalidStreamState, decoder.retryFrameAdmission(.{}));
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expectEqualDeep(paused, decoder.snapshot());
    try t.expectEqualDeep(needed, decoder.frameOutputFailure().?);
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, target.calls);

    try decoder.retryFrameOutput(.{ .frame_decoded_max = plain.len, .total_decoded_max = prior + plain.len });
    try t.expect(decoder.frameOutputFailure() == null);
    target.stop_after = first.len + 2;
    try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(target.sink()));
    try t.expectEqual(plain.len - first.len - 2, decoder.snapshot().pending_output);
    target.stop_after = null;
    const last_event = (try decoder.pumpNextBlock(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(Z.SourceSinkDecoder.BlockResult{ .block = .{
        .frame_input_offset = start,
        .next_input_offset = footer,
        .frame_output_written = plain.len,
        .next_output_offset = base + prior + plain.len,
        .block_output_written = plain.len - first.len,
        .block_count = 2,
        .last_block = true,
    } }, last_event);
    try t.expectEqual(reads, input.calls);
    try t.expectEqualDeep(saved, decoder.checkpoint());
    input.forbidden = &.{span(0, footer)};
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, prior + plain.len), result.output_written);
    try t.expectEqual(@as(Count, 2), result.data_frames);
    try t.expectEqual(@as(u64, fixture.len), result.next_input_offset);
    try t.expectEqualStrings(plain, &output);
    try t.expect(!input.forbidden_read);
}

fn compressedBlocks(comptime Z: type) !void {
    const original = try common.decodeHex(common.predefined_repeat_hex);
    defer t.allocator.free(original);
    const expected = try Z.decodeFrameAlloc(t.allocator, original);
    defer t.allocator.free(expected);
    const first_len = 1616;
    const second_len = 1299;
    const third_len = 103;
    const second = 325;
    const third = 794;
    const fourth = 877;
    var fixture: common.Fixture = .{};
    // Keep the libzstd corpus blocks and checksum, with a 4 KiB window and
    // no content-size field. The middle block uses 466 compressed bytes.
    common.appendDataHeader(&fixture, 0x04, 0x10, null);
    fixture.appendSlice(original[8..]);

    var storage: Storage = .{};
    var output: [3047]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(third, fixture.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{
        .retry_frame_output_limits = true,
        .decode = .{ .frame_decoded_max = first_len + 466 },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expectEqualDeep(Z.SourceSinkDecoder.FrameOutputFailure{
        .frame_input_offset = 0,
        .block_input_offset = second,
        .block_output_len = second_len,
        .frame_decoded_len = first_len + second_len,
        .total_decoded_len = first_len + second_len,
    }, decoder.frameOutputFailure().?);
    try t.expectEqual(first_len, target.written);
    input.forbidden = &.{span(0, fixture.len)};
    const reads = input.calls;
    try decoder.retryFrameOutput(.{ .frame_decoded_max = first_len + second_len });
    const second_event = (try decoder.pumpNextBlock(target.sink())) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(usize, second_len), second_event.block.block_output_written);
    try t.expectEqual(@as(u64, third), second_event.block.next_input_offset);
    try t.expectEqual(reads, input.calls);
    input.forbidden = &.{ span(0, third), span(fourth, fixture.len) };
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNextBlock(target.sink()));
    try t.expectEqualDeep(Z.SourceSinkDecoder.FrameOutputFailure{
        .frame_input_offset = 0,
        .block_input_offset = third,
        .block_output_len = third_len,
        .frame_decoded_len = first_len + second_len + third_len,
        .total_decoded_len = first_len + second_len + third_len,
    }, decoder.frameOutputFailure().?);
    input.forbidden = &.{span(0, fourth)};
    try decoder.retryFrameOutput(.{ .frame_decoded_max = expected.len });
    try t.expectEqual(@as(Count, expected.len), (try decoder.pump(target.sink())).output_written);
    try t.expectEqualSlices(u8, expected, &output);
    try t.expect(!input.forbidden_read);
}

fn verifiedRle(comptime Z: type, comptime corrupt: bool) !void {
    const first = "abc";
    const plain = first ++ "zzzzzz";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x04, 0, null);
    common.appendRawBlock(&fixture, first, false);
    const blocked = fixture.len;
    common.appendRleBlock(&fixture, 'z', plain.len - first.len, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);
    if (corrupt) fixture.storage[footer] ^= 1;

    var storage: Storage = .{};
    var output: [plain.len]u8 = @splat(canary);
    var scratch: [first.len]u8 = @splat(canary);
    var replacement: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(footer, fixture.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), storage.workspace(Z), &scratch, .{
        .retry_frame_output_limits = true,
        .decode = .{ .total_decoded_max = first.len },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expectEqual(@as(u64, blocked), decoder.frameOutputFailure().?.block_input_offset);
    try t.expectEqual(@as(Count, plain.len), decoder.frameOutputFailure().?.total_decoded_len);
    try t.expectEqualStrings(first, &scratch);
    try t.expectEqual(@as(usize, 0), decoder.snapshot().pending_output);
    try t.expect(decoder.requiredFrameScratchLen() == null);
    try t.expectEqual(@as(usize, 0), target.calls);

    input.forbidden = &.{span(0, fixture.len)};
    const reads = input.calls;
    try decoder.retryFrameOutput(.{ .total_decoded_max = plain.len });
    try t.expectError(error.OutputTooSmall, decoder.pumpNext(target.sink()));
    try t.expectEqual(@as(?Count, plain.len), decoder.requiredFrameScratchLen());
    try t.expectEqual(reads, input.calls);
    try decoder.replaceFrameScratch(&replacement);
    try t.expectEqualStrings(first, replacement[0..first.len]);
    input.forbidden = &.{span(0, footer)};
    if (corrupt) {
        try t.expectError(error.ChecksumMismatch, decoder.pump(target.sink()));
        try t.expectError(error.InvalidStreamState, decoder.retryFrameOutput(.{}));
        try t.expectError(error.ChecksumMismatch, decoder.pump(target.sink()));
        try t.expectEqual(@as(usize, 0), target.calls);
        try t.expectEqualDeep(Z.SourceStreamCheckpoint{}, decoder.checkpoint());
    } else {
        try t.expectEqual(@as(Count, plain.len), (try decoder.pump(target.sink())).output_written);
        try t.expectEqualStrings(plain, &output);
    }
    try t.expectEqualStrings(plain, &replacement);
    try t.expect(!input.forbidden_read);
}

fn legacyBlocks(comptime Z: type) !void {
    const first = "abc";
    const plain = first ++ "defghi";
    const first_block = "\x40\x00\x03" ++ first;
    const second_block = "\x40\x00\x06" ++ plain[first.len..];
    const end = "\xc0\x00\x00";
    var storage: Storage = .{};
    var workspace = storage.workspace(Z);
    workspace.legacy = try t.allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
    defer t.allocator.free(workspace.legacy);
    const headers = [_][]const u8{
        "\xfd\x2f\xb5\x1e",
        "\x22\xb5\x2f\xfd",
        "\x23\xb5\x2f\xfd",
        "\x24\xb5\x2f\xfd\x00",
        "\x25\xb5\x2f\xfd\x00",
        "\x26\xb5\x2f\xfd\x40\x09",
        "\x27\xb5\x2f\xfd\x00\x00",
    };
    for (headers) |header| {
        var fixture: common.Fixture = .{};
        fixture.appendSlice(header);
        fixture.appendSlice(first_block);
        const blocked = fixture.len;
        fixture.appendSlice(second_block);
        const footer = fixture.len;
        fixture.appendSlice(end);
        var output: [plain.len]u8 = @splat(canary);
        var target: TrackingSink = .{ .bytes = &output };
        var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(footer, fixture.len)} };
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.init(input.source(), workspace, .{
            .retry_frame_output_limits = true,
            .decode = .{ .max_block_size = 32, .frame_decoded_max = first.len },
        });
        try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
        try t.expectEqual(@as(u64, blocked), decoder.frameOutputFailure().?.block_input_offset);
        try t.expectEqual(@as(usize, plain.len - first.len), decoder.frameOutputFailure().?.block_output_len);
        try t.expectEqualStrings(first, output[0..first.len]);
        input.forbidden = &.{span(0, fixture.len)};
        const reads = input.calls;
        try decoder.retryFrameOutput(.{ .frame_decoded_max = plain.len });
        const event = (try decoder.pumpNextBlock(target.sink())) orelse return error.TestUnexpectedResult;
        try t.expectEqual(@as(?bool, null), event.block.last_block);
        try t.expectEqual(@as(Count, 2), event.block.block_count);
        try t.expectEqual(reads, input.calls);
        input.forbidden = &.{span(0, footer)};
        try t.expectEqual(@as(Count, plain.len), (try decoder.pump(target.sink())).output_written);
        try t.expectEqualStrings(plain, &output);
        try t.expect(!input.forbidden_read);
    }
}

fn refusalBoundaries(comptime Z: type) !void {
    const plain = "abcdefghi";
    var storage: Storage = .{};
    var output: [plain.len]u8 = undefined;
    var decoder: Z.SourceSinkDecoder = undefined;
    var target: TrackingSink = .{ .bytes = &output };

    var pledged: common.Fixture = .{};
    common.appendDataHeader(&pledged, 0x20, null, plain.len);
    const body = pledged.len;
    common.appendRawBlock(&pledged, plain, true);
    var input: common.TrackingSource = .{ .bytes = pledged.bytes(), .forbidden = &.{span(body, pledged.len)} };
    try decoder.init(input.source(), storage.workspace(Z), .{
        .retry_frame_admission_limits = true,
        .retry_frame_output_limits = true,
        .decode = .{ .frame_decoded_max = 3 },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try t.expectEqual(@as(?Count, plain.len), decoder.frameAdmissionFailure().?.content_size);
    try t.expect(decoder.frameOutputFailure() == null);
    try t.expectError(error.InvalidStreamState, decoder.retryFrameOutput(.{}));
    try t.expect(!input.forbidden_read);
    input.forbidden = &.{span(0, body)};
    try decoder.retryFrameAdmission(.{ .frame_decoded_max = plain.len });
    try t.expectEqual(@as(Count, plain.len), (try decoder.pump(target.sink())).output_written);

    var unpledged: common.Fixture = .{};
    common.appendDataHeader(&unpledged, 0, 0, null);
    common.appendRawBlock(&unpledged, plain[0..3], false);
    common.appendRawBlock(&unpledged, plain[3..], true);
    for ([_]Z.SourceSinkDecoder.Options{
        .{ .decode = .{ .frame_decoded_max = 3 } },
        .{ .decode = .{ .max_block_size = 3 }, .retry_frame_output_limits = true },
    }) |options| {
        input = .{ .bytes = unpledged.bytes() };
        target = .{ .bytes = &output };
        try decoder.init(input.source(), storage.workspace(Z), options);
        try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
        try t.expect(decoder.frameOutputFailure() == null);
        try t.expectError(error.InvalidStreamState, decoder.retryFrameOutput(.{ .frame_decoded_max = plain.len }));
        const reads = input.calls;
        const writes = target.calls;
        try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, target.calls);
        try t.expectEqual(@as(usize, 3), target.written);
    }
}

pub fn contracts(comptime Z: type) !void {
    try rawBlocks(Z, false);
    try rawBlocks(Z, true);
    try compressedBlocks(Z);
    try verifiedRle(Z, false);
    try verifiedRle(Z, true);
    try legacyBlocks(Z);
    try refusalBoundaries(Z);
}
