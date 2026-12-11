//! Header-only skippable quotas and cumulative checkpoint replay.
const std = @import("std");
const core = @import("../../core.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;
const Count = core.StreamCount;
const sentinel: u8 = 0xcd;

fn span(offset: usize, len: usize) common.Span {
    return .{ .offset = offset, .len = len };
}

fn expectRefusal(comptime Z: type, outcome: Z.SourceStreamOutcome, checkpoint: Z.SourceStreamCheckpoint, published: usize) !void {
    try t.expect(outcome == .failed);
    try t.expectEqual(error.OutputLimitExceeded, outcome.failed.err);
    try t.expectEqualDeep(Z.SourceStreamProgress{
        .checkpoint = checkpoint,
        .output_written = published,
        .complete_output_written = published,
    }, outcome.failed.progress);
    try t.expectEqual(@as(?Z.SourceStreamDataFrameInfo, null), outcome.failed.frame);
}

fn smallStream(comptime Z: type) !void {
    const before = "pre";
    const after = "post";
    const plain = before ++ after;
    var fixture: common.Fixture = .{};
    _ = common.appendSkippable(&fixture, 0, "abc");
    common.appendDataHeader(&fixture, 0x20, null, before.len);
    common.appendRawBlock(&fixture, before, true);
    const restart = common.appendSkippable(&fixture, 1, "wxyz");
    _ = common.appendSkippable(&fixture, 2, "");
    common.appendDataHeader(&fixture, 0x20, null, after.len);
    common.appendRawBlock(&fixture, after, true);

    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = restart,
        .decoded_len = before.len,
        .data_frames = 1,
        .skippable_frames = 1,
        .skippable_bytes = 3,
    };
    const complete: Z.SourceStreamCheckpoint = .{
        .compressed_offset = fixture.len,
        .decoded_len = plain.len,
        .data_frames = 2,
        .skippable_frames = 3,
        .skippable_bytes = 7,
    };
    var history: [8]u8 = undefined;
    var staging: [8]u8 = undefined;
    var literal: [17]u8 = undefined;
    var sequence: [17]u8 = undefined;
    const workspace: Z.SourceFrameWorkspace = .{
        .history = &history,
        .staging = &staging,
        .literal_page = &literal,
        .sequence_page = &sequence,
    };
    const tight: Z.SourceStreamDecodeOptions = .{ .max_frames = 5, .max_skippable_bytes = 6 };
    var exact = tight;
    exact.max_skippable_bytes = 7;
    var lower = tight;
    lower.max_skippable_bytes = 2;
    const skipped = [_]common.Span{ span(8, 3), span(restart + 8, 4) };
    const admission_guard = [_]common.Span{ skipped[0], span(restart + 8, fixture.len - restart - 8) };
    var source: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &admission_guard };
    const view = source.source();

    try t.expectError(error.OutputLimitExceeded, Z.inspectSourceStream(view, tight));
    var output: [plain.len + 1]u8 = @splat(sentinel);
    try t.expectError(error.OutputLimitExceeded, Z.decodeSourceStreamInto(view, &output, workspace, tight));
    try t.expectEqualStrings(before, output[0..before.len]);
    try t.expect(std.mem.allEqual(u8, output[before.len..], sentinel));
    var append: std.ArrayList(u8) = .empty;
    defer append.deinit(t.allocator);
    try append.appendSlice(t.allocator, "old");
    try t.expectError(error.OutputLimitExceeded, Z.decodeSourceStreamAppend(t.allocator, view, workspace, &append, tight));
    try t.expectEqualStrings("old" ++ before, append.items);
    try t.expectError(error.OutputLimitExceeded, Z.decodeSourceStreamAlloc(t.allocator, view, workspace, tight));
    try t.expect(!source.forbidden_read);

    for ([_]bool{ false, true }) |verified| {
        @memset(&output, sentinel);
        var frame_scratch: [8]u8 = undefined;
        source.forbidden = &admission_guard;
        const failed = if (verified)
            Z.decodeVerifiedSourceStreamIntoWithProgress(view, &output, workspace, &frame_scratch, tight, null)
        else
            Z.decodeSourceStreamIntoWithProgress(view, &output, workspace, tight, null);
        try expectRefusal(Z, failed, saved, before.len);
        try t.expectEqualStrings(before, output[0..before.len]);
        try t.expect(std.mem.allEqual(u8, output[before.len..], sentinel));
        try t.expect(!source.forbidden_read);

        source.forbidden = &.{span(0, fixture.len)};
        const calls = source.calls;
        try expectRefusal(Z, Z.decodeSourceStreamIntoWithProgress(view, output[before.len..], workspace, lower, saved), saved, 0);
        try t.expectEqual(calls, source.calls);

        source.forbidden = &.{ span(0, restart), span(restart + 8, fixture.len - restart - 8) };
        try expectRefusal(Z, Z.decodeSourceStreamIntoWithProgress(view, output[before.len..], workspace, tight, saved), saved, 0);
        try t.expect(!source.forbidden_read);

        source.forbidden = &.{ span(0, restart), skipped[1] };
        const resumed = if (verified)
            Z.decodeVerifiedSourceStreamIntoWithProgress(view, output[before.len..], workspace, &frame_scratch, exact, saved)
        else
            Z.decodeSourceStreamIntoWithProgress(view, output[before.len..], workspace, exact, saved);
        try t.expect(resumed == .complete);
        try t.expectEqualDeep(Z.SourceStreamProgress{
            .checkpoint = complete,
            .output_written = after.len,
            .complete_output_written = after.len,
        }, resumed.complete);
        try t.expect(!source.forbidden_read);
        try t.expectEqualStrings(plain, output[0..plain.len]);
        try t.expectEqual(@as(u8, sentinel), output[plain.len]);
    }

    source.forbidden = &skipped;
    const inspected = try Z.inspectSourceStream(view, exact);
    try t.expectEqual(complete.skippable_bytes, inspected.skippable_bytes);
    const result = try Z.decodeSourceStreamInto(view, &output, workspace, exact);
    try t.expectEqual(complete.skippable_bytes, result.skippable_bytes);
    try t.expect(!source.forbidden_read);

    var truncated: common.TrackingSource = .{ .bytes = fixture.bytes()[0..8] };
    try t.expectError(error.OutputLimitExceeded, Z.inspectSourceStream(truncated.source(), .{ .max_skippable_bytes = 2 }));
    try t.expectError(error.TruncatedFrame, Z.inspectSourceStream(truncated.source(), .{ .max_skippable_bytes = 3 }));
}

const SparseSource = struct {
    const first = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const second = "\x51\x2a\x4d\x18\x03\x00\x00\x00";
    const wide_len = std.math.maxInt(u32);
    const second_offset = @as(u64, wide_len) + first.len;
    const end = second_offset + second.len + 3;

    minimum: u64 = 0,

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *const SparseSource = @ptrCast(@alignCast(raw));
        if (offset < self.minimum) return error.SourceReadFailed;
        const bytes = if (offset < first.len)
            first[@intCast(offset)..]
        else if (offset >= second_offset and offset - second_offset < second.len)
            second[@intCast(offset - second_offset)..]
        else
            return error.SourceReadFailed;
        if (output.len > bytes.len) return error.SourceReadFailed;
        @memcpy(output, bytes[0..output.len]);
        return output.len;
    }
};

fn wideStream(comptime Z: type) !void {
    var sparse: SparseSource = .{};
    const source: Z.ByteSource = .{ .context = &sparse, .len = SparseSource.end, .read_at = SparseSource.readAt };
    const tight: Z.SourceStreamDecodeOptions = .{ .max_skippable_bytes = @as(Count, SparseSource.wide_len) + 2 };
    var cursor = try Z.SourceStreamCursor.initWithLimits(source, .standard, .{ .max_skippable_bytes = tight.max_skippable_bytes });
    try t.expect((try cursor.next()).? == .skippable);
    try t.expectError(error.OutputLimitExceeded, cursor.next());
    try t.expectEqual(SparseSource.second_offset, cursor.offset());
    try t.expectEqual(@as(Count, SparseSource.wide_len), cursor.skippableBytes());
    try t.expect(!cursor.pending());

    const saved: Z.SourceStreamCheckpoint = .{
        .compressed_offset = SparseSource.second_offset,
        .skippable_frames = 1,
        .skippable_bytes = SparseSource.wide_len,
    };
    const workspace: Z.SourceFrameWorkspace = .{
        .history = &.{},
        .staging = &.{},
        .literal_page = &.{},
        .sequence_page = &.{},
    };
    try expectRefusal(Z, Z.decodeSourceStreamIntoWithProgress(source, &.{}, workspace, tight, null), saved, 0);
    sparse.minimum = SparseSource.second_offset;
    var exact = tight;
    exact.max_skippable_bytes += 1;
    const resumed = Z.decodeSourceStreamIntoWithProgress(source, &.{}, workspace, exact, saved);
    try t.expect(resumed == .complete);
    try t.expectEqualDeep(Z.SourceStreamProgress{
        .checkpoint = .{
            .compressed_offset = SparseSource.end,
            .skippable_frames = 2,
            .skippable_bytes = @as(Count, SparseSource.wide_len) + 3,
        },
    }, resumed.complete);
}

pub fn contracts(comptime Z: type) !void {
    try smallStream(Z);
    try wideStream(Z);
}
