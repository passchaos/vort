//! Frame verification and resumable publication for a callback sink.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const legacy_support = @import("../legacy/test_support.zig");
const legacy_v07 = @import("../legacy/v07_tests.zig");
const common = @import("stream_cursor_tests/common.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

const TrackingSink = struct {
    output: []u8,
    offset: u64 = 0,
    stop_after: ?usize = null,
    written: usize = 0,
    calls: usize = 0,
    finish_calls: usize = 0,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(context));
        self.calls += 1;
        const expected = std.math.add(u64, self.offset, self.written) catch return error.SinkWriteFailed;
        const end = self.stop_after orelse self.output.len;
        if (offset != expected or bytes.len == 0 or bytes.len > 3 or self.written >= end)
            return error.SinkWriteFailed;
        const accepted = @min(bytes.len, end - self.written, 2);
        @memcpy(self.output[self.written..][0..accepted], bytes[0..accepted]);
        self.written += accepted;
        return accepted;
    }

    fn setLen(context: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *TrackingSink = @ptrCast(@alignCast(context));
        self.finish_calls += 1;
        return error.SinkWriteFailed;
    }
};

fn span(offset: usize, len: usize) common.Span {
    return .{ .offset = offset, .len = len };
}

fn expectProgress(decoder: anytype, input_offset: u64, output_base: u64, written: Count, complete: Count, pending: usize, frames: Count) !void {
    const progress = decoder.snapshot();
    try t.expectEqual(input_offset, progress.next_input_offset);
    try t.expectEqual(output_base + written, progress.next_output_offset);
    try t.expectEqual(written, progress.output_written);
    try t.expectEqual(complete, progress.complete_output_written);
    try t.expectEqual(pending, progress.pending_output);
    try t.expectEqual(frames, progress.data_frames);
}

fn preflight(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    var input: common.TrackingSource = .{ .bytes = "unused", .mode = .fail };
    var decoder: Z.SourceSinkDecoder = undefined;
    var scratch: [8]u8 = @splat(canary);
    const dictionary = Z.NativeDictionary.init(77, &scratch);
    var entries = [_]Z.NativeDictionary{dictionary};
    const set = Z.NativeDictionarySet.init(&entries);
    const Case = struct {
        scratch: []u8,
        options: Z.SourceStreamDecodeOptions = .{},
    };
    for ([_]Case{
        .{ .scratch = &scratch, .options = .{ .ignore_checksum = true } },
        .{ .scratch = std.mem.asBytes(&decoder)[1..2] },
        .{ .scratch = workspace.history[1..] },
        .{ .scratch = workspace.staging[1..] },
        .{ .scratch = workspace.literal_page[1..] },
        .{ .scratch = workspace.sequence_page[1..] },
        .{ .scratch = scratch[1..], .options = .{ .dictionary = dictionary } },
        .{ .scratch = scratch[1..], .options = .{ .dictionary_set = set } },
        .{ .scratch = std.mem.asBytes(&entries), .options = .{ .dictionary_set = set } },
    }) |case| {
        try t.expectError(error.InvalidBlockPlan, decoder.initVerified(input.source(), workspace, case.scratch, .{ .decode = case.options }));
    }
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqualDeep([_]Z.NativeDictionary{dictionary}, entries);
    try t.expect(std.mem.allEqual(u8, &scratch, canary));
}

fn readAndWriteRetries(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    const first = "first block";
    const last = "zzzzz";
    const plain = first ++ last;
    const output_base: u64 = 71;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, first, false);
    const second_block = fixture.len;
    common.appendRleBlock(&fixture, 'z', last.len, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);

    var scratch: [plain.len]u8 = undefined;
    var replacement: [plain.len]u8 = undefined;
    var output: [plain.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .offset = output_base, .stop_after = 3 };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(footer - 1, 1)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), workspace, &scratch, .{ .output_offset = output_base });

    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try t.expect(input.forbidden_read);
    try expectProgress(&decoder, 0, output_base, 0, 0, 0, 0);
    try t.expectEqual(@as(usize, 0), target.calls);

    input.forbidden = &.{ span(0, second_block), span(footer, fixture.len - footer) };
    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try expectProgress(&decoder, 0, output_base, 0, 0, 0, 0);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expect(std.mem.allEqual(u8, &output, canary));

    // Allow only the footer. A sink retry must subsequently need no source bytes.
    input.forbidden = &.{span(0, footer)};
    input.forbidden_read = false;
    try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectProgress(&decoder, 0, output_base, 3, 0, plain.len - 3, 0);
    try t.expect(!decoder.snapshot().done);
    try t.expectEqualStrings(plain[0..3], output[0..3]);
    try t.expect(std.mem.allEqual(u8, output[3..], canary));
    try t.expectError(error.InvalidStreamState, decoder.replaceFrameScratch(&replacement));

    const verified_reads = input.calls;
    input.forbidden = &.{span(0, fixture.len)};
    try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
    try t.expectEqual(verified_reads, input.calls);
    try expectProgress(&decoder, 0, output_base, 3, 0, plain.len - 3, 0);

    target.stop_after = null;
    const result = try decoder.pump(target.sink());
    try t.expectEqual(verified_reads, input.calls);
    try t.expectEqual(@as(Count, fixture.len), result.input_read);
    try t.expectEqual(@as(Count, plain.len), result.output_written);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try expectProgress(&decoder, fixture.len, output_base, plain.len, plain.len, 0, 1);
    try t.expect(decoder.snapshot().done);
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqual(canary, output[plain.len]);
    try t.expectEqual(@as(usize, 0), target.finish_calls);

    const completed_writes = target.calls;
    try t.expectEqualDeep(result, try decoder.pump(target.sink()));
    try t.expectEqual(verified_reads, input.calls);
    try t.expectEqual(completed_writes, target.calls);
}

fn scratchGrowth(comptime Z: type, workspace: Z.SourceFrameWorkspace, comptime declared: bool, comptime same_backing: bool) !void {
    const first = "one";
    const last = "bbbbbb";
    const plain = first ++ last;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, if (declared) 0x24 else 0x04, if (declared) null else 0, if (declared) plain.len else null);
    const header = fixture.len;
    common.appendRawBlock(&fixture, first, false);
    common.appendRleBlock(&fixture, 'b', last.len, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);

    var scratch: [plain.len]u8 = @splat(canary);
    var replacement: [plain.len]u8 = @splat(canary);
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    const retained_end = if (declared) header else footer;
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(retained_end, fixture.len - retained_end)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    const initial_len = if (declared) plain.len - 1 else first.len;
    try decoder.initVerified(input.source(), workspace, scratch[0..initial_len], .{});
    try t.expectEqual(@as(?u64, null), decoder.requiredFrameScratchLen());

    try t.expectError(error.OutputTooSmall, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?u64, plain.len), decoder.requiredFrameScratchLen());
    try expectProgress(&decoder, 0, 0, 0, 0, 0, 0);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expect(std.mem.allEqual(u8, &output, canary));
    if (declared) {
        try t.expect(std.mem.allEqual(u8, &scratch, canary));
    } else {
        try t.expectEqualStrings(first, scratch[0..first.len]);
        try t.expect(std.mem.allEqual(u8, scratch[first.len..], canary));
    }

    const blocked_reads = input.calls;
    input.forbidden = &.{span(0, retained_end)};
    try t.expectError(error.OutputTooSmall, decoder.pump(target.sink()));
    try t.expectEqual(blocked_reads, input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expectError(error.InvalidBlockPlan, decoder.replaceFrameScratch(workspace.staging));
    try t.expectEqual(@as(?u64, plain.len), decoder.requiredFrameScratchLen());

    const grown: []u8 = if (same_backing) &scratch else &replacement;
    try decoder.replaceFrameScratch(grown);
    if (!same_backing) @memset(&scratch, canary);
    try t.expectEqual(blocked_reads, input.calls);
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?u64, null), decoder.requiredFrameScratchLen());
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqualStrings(plain, &output);
}

fn rejectedFrame(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    const first = "good";
    const last = "unpublishable";
    const skipped = "skip";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, first.len);
    common.appendRawBlock(&fixture, first, true);
    common.appendChecksum(&fixture, first);
    _ = common.appendSkippable(&fixture, 3, skipped);
    const second_frame = fixture.len;
    common.appendDataHeader(&fixture, 0x24, null, last.len);
    common.appendRawBlock(&fixture, last, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, last);

    var scratch: [last.len]u8 = undefined;
    for ([_]bool{ true, false }) |bad_checksum| {
        var output: [first.len + last.len]u8 = @splat(canary);
        var target: TrackingSink = .{ .output = &output };
        const end = if (bad_checksum) fixture.len else fixture.len - 1;
        if (bad_checksum) fixture.storage[footer] ^= 1;
        defer if (bad_checksum) {
            fixture.storage[footer] ^= 1;
        };
        var input: common.TrackingSource = .{
            .bytes = fixture.bytes()[0..end],
            .forbidden = &.{span(second_frame - skipped.len, skipped.len)},
        };
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.initVerified(input.source(), workspace, &scratch, .{});
        const failure = if (bad_checksum) error.ChecksumMismatch else error.TruncatedFrame;
        try t.expectError(failure, decoder.pump(target.sink()));
        try t.expect(!input.forbidden_read);
        try expectProgress(&decoder, second_frame, 0, first.len, first.len, 0, 1);
        try t.expectEqual(@as(Count, 1), decoder.snapshot().skippable_frames);
        try t.expectEqual(@as(Count, skipped.len), decoder.snapshot().skippable_bytes);
        try t.expect(!decoder.snapshot().done);
        try t.expectEqual(@as(usize, first.len), target.written);
        try t.expectEqualStrings(first, output[0..first.len]);
        try t.expect(std.mem.allEqual(u8, output[first.len..], canary));

        const reads = input.calls;
        const writes = target.calls;
        try t.expectError(failure, decoder.pump(target.sink()));
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, target.calls);
    }
}

fn emptyFrame(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, 0);
    common.appendRawBlock(&fixture, "", true);
    common.appendChecksum(&fixture, "");
    var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
    var target: TrackingSink = .{ .output = &.{} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), workspace, &.{}, .{ .decode = .{ .frame_decoded_max = 0, .total_decoded_max = 0 } });
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, fixture.len), result.input_read);
    try expectProgress(&decoder, fixture.len, 0, 0, 0, 0, 1);
    try t.expect(decoder.snapshot().done);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
}

const WideSource = struct {
    const start: u64 = (1 << 32) + 5;
    const skip = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const skipped = std.math.maxInt(u32);
    const frame_start = start + skip.len + skipped;
    const plain = "wide";
    const frame = "\x28\xb5\x2f\xfd\x00\x00\x21\x00\x00" ++ plain;
    const end = frame_start + frame.len;

    fn readAt(_: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        for ([_]u64{ start, frame_start }, [_][]const u8{ skip, frame }) |base, bytes| {
            if (offset < base or offset - base >= bytes.len) continue;
            const local: usize = @intCast(offset - base);
            const amount = @min(output.len, bytes.len - local, 2);
            @memcpy(output[0..amount], bytes[local..][0..amount]);
            return amount;
        }
        return error.SourceReadFailed;
    }
};

fn wideRanges(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    const plain = WideSource.plain;
    var context: u8 = undefined;
    const input: Z.ByteSource = .{ .context = &context, .len = WideSource.end + 1, .read_at = WideSource.readAt, .max_read_size = 3 };
    const maximum: u64 = std.math.maxInt(u64);
    var scratch: [plain.len]u8 = undefined;
    for ([_]bool{ false, true }) |overflow| {
        const output_base = maximum - @as(u64, plain.len) + @as(u64, @intFromBool(overflow));
        var output: [plain.len]u8 = @splat(canary);
        var target: TrackingSink = .{ .output = &output, .offset = output_base };
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.initVerified(input, workspace, &scratch, .{
            .input_offset = WideSource.start,
            .input_len = WideSource.end - WideSource.start,
            .output_offset = output_base,
            .decode = .{ .max_skippable_bytes = WideSource.skipped },
        });
        if (overflow) {
            // The first bytes would fit. Check the whole range before writing.
            try t.expectError(error.IntegerOverflow, decoder.pump(target.sink()));
            const progress = decoder.snapshot();
            try t.expectEqual(WideSource.frame_start, progress.next_input_offset);
            try t.expectEqual(output_base, progress.next_output_offset);
            try t.expectEqual(@as(Count, 0), progress.output_written);
            try t.expectEqual(@as(Count, 0), progress.complete_output_written);
            try t.expectEqual(@as(Count, 0), progress.data_frames);
            try t.expectEqual(@as(usize, 0), target.calls);
            try t.expect(std.mem.allEqual(u8, &output, canary));
        } else {
            const result = try decoder.pump(target.sink());
            try t.expectEqual(@as(Count, WideSource.end - WideSource.start), result.input_read);
            try t.expectEqual(@as(u64, maximum), result.next_output_offset);
            try t.expectEqual(@as(Count, WideSource.skipped), result.skippable_bytes);
            try expectProgress(&decoder, WideSource.end, output_base, plain.len, plain.len, 0, 1);
            try t.expectEqualStrings(plain, &output);
        }
        try t.expectEqual(@as(Count, 1), decoder.snapshot().skippable_frames);
    }
}

fn dictionaryWait(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    const dictionary_bytes = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.dict.hex"));
    defer t.allocator.free(dictionary_bytes);
    const wire = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.frame.hex"));
    defer t.allocator.free(wire);
    const trained = (try Z.NativeDictionary.initFromStandardDictionary(dictionary_bytes)).dictionary;
    const expected = try Z.decodeFrameAllocWithDictionary(t.allocator, wire, trained);
    defer t.allocator.free(expected);

    const prefix = "prior";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, prefix.len);
    common.appendRawBlock(&fixture, prefix, true);
    const trained_start = common.appendFrame(&fixture, wire);
    const trained_body = trained_start + 4 + 1 + @sizeOf(u32) + @sizeOf(u16);
    var scratch: [4096]u8 = undefined;
    var output: [4096]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output };
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(trained_body, fixture.len - trained_body)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), workspace, &scratch, .{});
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    try t.expectError(error.NeedDictionary, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectProgress(&decoder, trained_start, 0, prefix.len, prefix.len, 0, 1);

    const reads = input.calls;
    const writes = target.calls;
    try t.expectError(error.DictionaryMismatch, decoder.setDictionary(Z.NativeDictionary.init(trained.id ^ 1, "wrong ID")));
    try t.expectError(error.InvalidBlockPlan, decoder.setDictionary(Z.NativeDictionary.init(trained.id, scratch[1..8])));
    try t.expectEqual(@as(?u32, trained.id), decoder.requiredDictionaryId());
    try decoder.setDictionary(trained);
    try t.expectError(error.InvalidBlockPlan, decoder.replaceFrameScratch(dictionary_bytes));
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, target.calls);

    input.forbidden = &.{span(0, trained_body)};
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(Count, 2), result.data_frames);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    const complete = prefix.len + expected.len;
    try expectProgress(&decoder, fixture.len, 0, complete, complete, 0, 2);
    try t.expectEqualStrings(prefix, output[0..prefix.len]);
    try t.expectEqualSlices(u8, expected, output[prefix.len..complete]);
    try t.expect(std.mem.allEqual(u8, output[complete..], canary));
}

fn legacyFrame(comptime Z: type, workspace: Z.SourceFrameWorkspace) !void {
    const legacy = legacy_v07.fixtures[0];
    const wire = try legacy_support.decodeHex(legacy.name ++ ".frame.hex");
    defer t.allocator.free(wire);
    const end_mark = wire.len - 3;
    var buffers = workspace;
    buffers.legacy = try t.allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
    defer t.allocator.free(buffers.legacy);

    var scratch: [legacy.output_len]u8 = undefined;
    var output: [legacy.output_len]u8 = @splat(canary);
    var target: TrackingSink = .{ .output = &output, .stop_after = 3 };
    var input: common.TrackingSource = .{ .bytes = wire, .forbidden = &.{span(end_mark, 3)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    const options: Z.SourceSinkDecoder.Options = .{ .decode = .{ .max_block_size = 256 } };
    try t.expectError(error.InvalidBlockPlan, decoder.initVerified(input.source(), buffers, buffers.legacy[1..2], options));
    try t.expectEqual(@as(usize, 0), input.calls);
    try decoder.initVerified(input.source(), buffers, &scratch, options);
    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try t.expect(input.forbidden_read);
    try t.expectEqual(@as(usize, 0), target.calls);
    try expectProgress(&decoder, 0, 0, 0, 0, 0, 0);

    input.forbidden = &.{span(0, end_mark)};
    input.forbidden_read = false;
    try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectProgress(&decoder, 0, 0, 3, 0, legacy.output_len - 3, 0);
    const reads = input.calls;
    target.stop_after = null;
    _ = try decoder.pump(target.sink());
    try t.expectEqual(reads, input.calls);
    try expectProgress(&decoder, wire.len, 0, output.len, output.len, 0, 1);
    try legacy_support.expectHash(legacy.output_hash, &output);

    wire[wire.len - 1] ^= 1;
    input.forbidden = &.{};
    @memset(&output, canary);
    target = .{ .output = &output };
    try decoder.initVerified(input.source(), buffers, &scratch, options);
    try t.expectError(error.ChecksumMismatch, decoder.pump(target.sink()));
    try expectProgress(&decoder, 0, 0, 0, 0, 0, 0);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expect(std.mem.allEqual(u8, &output, canary));
}

pub fn contracts(comptime Z: type) !void {
    var history: [4096]u8 = undefined;
    var staging: [4096]u8 = undefined;
    var literal: [17]u8 = undefined;
    var sequence: [17]u8 = undefined;
    const workspace: Z.SourceFrameWorkspace = .{
        .history = &history,
        .staging = &staging,
        .literal_page = &literal,
        .sequence_page = &sequence,
    };
    try preflight(Z, workspace);
    try readAndWriteRetries(Z, workspace);
    try scratchGrowth(Z, workspace, true, true);
    try scratchGrowth(Z, workspace, false, true);
    try scratchGrowth(Z, workspace, false, false);
    try rejectedFrame(Z, workspace);
    try emptyFrame(Z, workspace);
    try wideRanges(Z, workspace);
    try dictionaryWait(Z, workspace);
    try legacyFrame(Z, workspace);
}
