//! Source-to-sink progress, block replay, and frame publication contracts.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const legacy_support = @import("../legacy/test_support.zig");
const legacy_v07 = @import("../legacy/v07_tests.zig");
const t = std.testing;

const Count = common.core.StreamCount;
const canary: u8 = 0xa5;

fn span(start: usize, len: usize) common.Span {
    return .{ .offset = start, .len = len };
}

const TrackingSink = struct {
    const Refusal = enum { callback_error, zero, excessive };

    bytes: []u8,
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    finish_calls: usize = 0,
    stop_after: ?usize = null,
    refusal: Refusal = .callback_error,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or input.len == 0 or input.len > 3)
            return error.SinkWriteFailed;
        const stop = self.stop_after orelse self.bytes.len;
        if (self.written == stop) return switch (self.refusal) {
            .callback_error => error.SinkWriteFailed,
            .zero => 0,
            .excessive => input.len + 1,
        };
        const accepted = @min(input.len, 2, stop - self.written);
        @memcpy(self.bytes[self.written..][0..accepted], input[0..accepted]);
        self.written += accepted;
        return accepted;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.finish_calls += 1;
        return error.SinkWriteFailed;
    }
};

fn Storage(comptime size: usize) type {
    return struct {
        history: [size]u8 = undefined,
        staging: [size]u8 = undefined,
        literal: [17]u8 = undefined,
        sequence: [17]u8 = undefined,

        fn workspace(self: *@This(), comptime Z: type) Z.SourceFrameWorkspace {
            return .{
                .history = &self.history,
                .staging = &self.staging,
                .literal_page = &self.literal,
                .sequence_page = &self.sequence,
            };
        }
    };
}

fn expectProgress(decoder: anytype, input: u64, output_base: u64, published: Count, complete: Count, pending: usize) !void {
    const progress = decoder.snapshot();
    try t.expectEqual(input, progress.next_input_offset);
    try t.expectEqual(output_base + published, progress.next_output_offset);
    try t.expectEqual(published, progress.output_written);
    try t.expectEqual(complete, progress.complete_output_written);
    try t.expectEqual(pending, progress.pending_output);
}

fn sameFrameRetries(comptime Z: type) !void {
    const first = "first block";
    const last = "zzzzz";
    const plain = first ++ last;
    const output_base: u64 = 37;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, first, false);
    const second_block = fixture.len;
    common.appendRleBlock(&fixture, 'z', last.len, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);

    var storage: Storage(plain.len) = .{};
    var output: [plain.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output, .base = output_base, .stop_after = 3 };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{span(second_block, fixture.len - second_block)},
    };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{ .output_offset = output_base });
    try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectProgress(&decoder, 0, output_base, 3, 0, first.len - 3);
    try t.expect(!decoder.snapshot().done);
    try t.expectEqualStrings(first[0..3], output[0..3]);
    try t.expect(std.mem.allEqual(u8, output[3..], canary));

    const suspended_reads = input.calls;
    for ([_]TrackingSink.Refusal{ .zero, .excessive }) |refusal| {
        target.refusal = refusal;
        try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
        try t.expectEqual(suspended_reads, input.calls);
        try expectProgress(&decoder, 0, output_base, 3, 0, first.len - 3);
    }

    // The first block is already decoded. Resume its writes and fault on the
    // next block's payload with no reads of the committed source prefix.
    target.stop_after = null;
    input.forbidden = &.{ span(0, second_block), span(footer - 1, 1) };
    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try t.expect(input.forbidden_read);
    try expectProgress(&decoder, 0, output_base, first.len, 0, 0);
    try t.expectEqualStrings(first, output[0..first.len]);
    try t.expect(std.mem.allEqual(u8, output[first.len..], canary));

    // The next retry may replay the second block, then stop at its footer.
    input.forbidden = &.{ span(0, second_block), span(footer, 4) };
    input.forbidden_read = false;
    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try t.expect(input.forbidden_read);
    try expectProgress(&decoder, 0, output_base, plain.len, 0, 0);
    try t.expectEqualStrings(plain, output[0..plain.len]);

    input.forbidden = &.{span(0, footer)};
    input.forbidden_read = false;
    const completed_writes = target.calls;
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, fixture.len), result.input_read);
    try t.expectEqual(@as(Count, plain.len), result.output_written);
    try t.expectEqual(@as(u64, fixture.len), result.next_input_offset);
    try t.expectEqual(output_base + plain.len, result.next_output_offset);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqual(@as(Count, 0), result.skippable_frames);
    try t.expectEqual(@as(Count, 0), result.skippable_bytes);
    try expectProgress(&decoder, fixture.len, output_base, plain.len, plain.len, 0);
    try t.expect(decoder.snapshot().done);
    try t.expect(!input.forbidden_read);
    try t.expectEqual(completed_writes, target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
    try t.expectEqual(canary, output[plain.len]);

    const completed_reads = input.calls;
    try t.expectEqualDeep(result, try decoder.pump(target.sink()));
    try t.expectEqual(completed_reads, input.calls);
    try t.expectEqual(completed_writes, target.calls);
}

fn checksumAndLimits(comptime Z: type) !void {
    const good = "good";
    const tail = "bad checksum";
    const plain = good ++ tail;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, good.len);
    common.appendRawBlock(&fixture, good, true);
    _ = common.appendSkippable(&fixture, 3, "xyz");
    const next_frame = fixture.len;
    const skip_payload = span(next_frame - 3, 3);
    common.appendDataHeader(&fixture, 0x24, null, tail.len);
    const next_body = fixture.len;
    common.appendRawBlock(&fixture, tail, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, tail);
    fixture.storage[footer] ^= 1;

    var storage: Storage(tail.len) = .{};
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{skip_payload} };
    var output: [plain.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{});
    try t.expectError(error.ChecksumMismatch, decoder.pump(target.sink()));
    try expectProgress(&decoder, next_frame, 0, plain.len, good.len, 0);
    try t.expectEqual(@as(Count, 1), decoder.snapshot().data_frames);
    try t.expectEqual(@as(Count, 1), decoder.snapshot().skippable_frames);
    try t.expectEqual(@as(Count, 3), decoder.snapshot().skippable_bytes);
    try t.expect(!decoder.snapshot().done);
    try t.expect(!input.forbidden_read);
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqual(canary, output[plain.len]);

    // Both quotas reject the next frame from its header and preserve the
    // committed counts for the preceding data and skippable elements.
    input.forbidden = &.{ skip_payload, span(next_body, fixture.len - next_body) };
    for ([_]Z.SourceStreamDecodeOptions{
        .{ .max_frames = 2 },
        .{ .total_decoded_max = plain.len - 1 },
    }) |limits| {
        @memset(&output, canary);
        target = .{ .bytes = &output };
        try decoder.init(input.source(), storage.workspace(Z), .{ .decode = limits });
        try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
        try expectProgress(&decoder, next_frame, 0, good.len, good.len, 0);
        try t.expectEqual(@as(Count, 1), decoder.snapshot().data_frames);
        try t.expectEqual(@as(Count, 1), decoder.snapshot().skippable_frames);
        try t.expectEqualStrings(good, output[0..good.len]);
        try t.expect(std.mem.allEqual(u8, output[good.len..], canary));
        try t.expect(!input.forbidden_read);
        try t.expectEqual(@as(usize, 0), target.finish_calls);
    }

    var aliased = storage.workspace(Z);
    aliased.staging = aliased.history;
    const reads = input.calls;
    try t.expectError(error.InvalidBlockPlan, decoder.init(input.source(), aliased, .{}));
    try t.expectEqual(reads, input.calls);
}

const WideSource = struct {
    const base: u64 = (1 << 32) + 17;
    const first = "\x50\x2a\x4d\x18\xff\xff\xff\xff";
    const second = "\x51\x2a\x4d\x18\x03\x00\x00\x00";
    const last = "\x28\xb5\x2f\xfd\x20\x01\x09\x00\x00w";
    const first_len: u64 = std.math.maxInt(u32);
    const second_offset = base + first.len + first_len;
    const last_offset = second_offset + second.len + 3;
    const end = last_offset + last.len;

    fn readAt(_: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        for ([_]u64{ base, second_offset, last_offset }, [_][]const u8{ first, second, last }) |start, bytes| {
            if (offset < start or offset - start >= bytes.len) continue;
            const local: usize = @intCast(offset - start);
            const amount = @min(2, output.len, bytes.len - local);
            @memcpy(output[0..amount], bytes[local..][0..amount]);
            return amount;
        }
        return error.SourceReadFailed;
    }
};

fn wideRange(comptime Z: type) !void {
    const output_base: u64 = (1 << 40) + 23;
    const skipped: Count = WideSource.first_len + 3;
    var context: u8 = undefined;
    const input: Z.ByteSource = .{
        .context = &context,
        .len = WideSource.end + 1,
        .read_at = WideSource.readAt,
        .max_read_size = 3,
    };
    var storage: Storage(1) = .{};
    var output: [2]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output, .base = output_base };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input, storage.workspace(Z), .{
        .input_offset = WideSource.base,
        .input_len = WideSource.end - WideSource.base,
        .output_offset = output_base,
        .decode = .{ .max_skippable_bytes = skipped - 1 },
    });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(target.sink()));
    try expectProgress(&decoder, WideSource.second_offset, output_base, 0, 0, 0);
    try t.expectEqual(@as(Count, 1), decoder.snapshot().skippable_frames);
    try t.expectEqual(@as(Count, WideSource.first_len), decoder.snapshot().skippable_bytes);
    try t.expectEqual(@as(usize, 0), target.calls);

    try decoder.init(input, storage.workspace(Z), .{
        .input_offset = WideSource.base,
        .input_len = WideSource.end - WideSource.base,
        .output_offset = output_base,
        .decode = .{ .max_skippable_bytes = skipped, .max_frames = 3 },
    });
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, WideSource.end - WideSource.base), result.input_read);
    try t.expectEqual(WideSource.end, result.next_input_offset);
    try t.expectEqual(output_base + 1, result.next_output_offset);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqual(@as(Count, 2), result.skippable_frames);
    try t.expectEqual(skipped, result.skippable_bytes);
    try expectProgress(&decoder, WideSource.end, output_base, 1, 1, 0);
    try t.expectEqualSlices(u8, &.{ 'w', canary }, &output);
    try t.expectEqual(@as(usize, 0), target.finish_calls);

    // One accepted byte can end exactly at maxInt(u64). Starting there
    // would overflow before the sink could acknowledge any bytes.
    const max_offset = std.math.maxInt(u64);
    for ([_]u64{ max_offset - 1, max_offset }) |base| {
        target = .{ .bytes = &output, .base = base };
        try decoder.init(input, storage.workspace(Z), .{
            .input_offset = WideSource.last_offset,
            .input_len = WideSource.last.len,
            .output_offset = base,
        });
        if (base == max_offset) {
            try t.expectError(error.IntegerOverflow, decoder.pump(target.sink()));
            try expectProgress(&decoder, WideSource.last_offset, base, 0, 0, 1);
            try t.expectEqual(@as(usize, 0), target.calls);
        } else {
            const exact = try decoder.pump(target.sink());
            try t.expectEqual(max_offset, exact.next_output_offset);
            try t.expectEqual(@as(usize, 1), target.written);
        }
    }
}

fn dictionaryChanges(comptime Z: type) !void {
    const dictionary_bytes = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.dict.hex"));
    defer t.allocator.free(dictionary_bytes);
    const wire = try common.decodeHex(@embedFile("../testdata/libzstd-trained-repeat.frame.hex"));
    defer t.allocator.free(wire);
    const trained = (try Z.NativeDictionary.initFromStandardDictionary(dictionary_bytes)).dictionary;
    const expected = try Z.decodeFrameAllocWithDictionary(t.allocator, wire, trained);
    defer t.allocator.free(expected);
    const prefix = "start";
    const tail = "tail";
    const other = Z.NativeDictionary.init(7, "other history");
    const trained_header_len = 4 + 1 + @sizeOf(u32) + @sizeOf(u16);
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, prefix.len);
    common.appendRawBlock(&fixture, prefix, true);
    const trained_start = common.appendFrame(&fixture, wire);
    const other_start = common.appendFrame(&fixture, "\x28\xb5\x2f\xfd\x21\x07\x04\x21\x00\x00" ++ tail);

    var storage: Storage(4096) = .{};
    var output: [4096]u8 = undefined;
    var target: TrackingSink = .{ .bytes = &output };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{span(trained_start + trained_header_len, fixture.len - trained_start - trained_header_len)},
    };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{});
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    try t.expectError(error.NeedDictionary, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?u32, trained.id), decoder.requiredDictionaryId());
    try expectProgress(&decoder, trained_start, 0, prefix.len, prefix.len, 0);
    try t.expectError(error.DictionaryMismatch, decoder.setDictionary(other));
    try t.expectEqual(@as(?u32, trained.id), decoder.requiredDictionaryId());
    try decoder.setDictionary(trained);

    input.forbidden = &.{ span(0, trained_start), span(other_start + 7, fixture.len - other_start - 7) };
    try t.expectError(error.DictionaryMismatch, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(?u32, other.id), decoder.requiredDictionaryId());
    const complete = prefix.len + expected.len;
    try expectProgress(&decoder, other_start, 0, complete, complete, 0);
    try t.expectEqualStrings(prefix, output[0..prefix.len]);
    try t.expectEqualSlices(u8, expected, output[prefix.len..complete]);

    try decoder.setDictionary(other);
    input.forbidden = &.{span(0, other_start)};
    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, 3), result.data_frames);
    try t.expectEqual(@as(Count, complete + tail.len), result.output_written);
    try t.expectEqualStrings(tail, output[complete..target.written]);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
}

fn legacyRetries(comptime Z: type) !void {
    const legacy = legacy_v07.fixtures[0];
    const wire = try legacy_support.decodeHex(legacy.name ++ ".frame.hex");
    defer t.allocator.free(wire);
    const before = "old";
    const after = "new";
    const footer_size = 3;
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x20, null, before.len);
    common.appendRawBlock(&fixture, before, true);
    const legacy_start = common.appendFrame(&fixture, wire);
    const legacy_end = fixture.len;
    const footer = legacy_end - footer_size;
    common.appendDataHeader(&fixture, 0x20, null, after.len);
    common.appendRawBlock(&fixture, after, true);

    var storage: Storage(259) = .{};
    var workspace = storage.workspace(Z);
    workspace.legacy = try t.allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
    defer t.allocator.free(workspace.legacy);
    var output: [before.len + legacy.output_len + after.len]u8 = undefined;
    var target: TrackingSink = .{ .bytes = &output, .stop_after = before.len + 3 };
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{span(footer, fixture.len - footer)},
    };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), workspace, .{ .decode = .{ .max_block_size = 256 } });
    try t.expectError(error.SinkWriteFailed, decoder.pump(target.sink()));
    try t.expect(!input.forbidden_read);
    try expectProgress(&decoder, legacy_start, 0, before.len + 3, before.len, legacy.output_len - 3);
    try t.expectEqual(@as(Count, 1), decoder.snapshot().data_frames);

    target.stop_after = null;
    input.forbidden = &.{ span(0, footer), span(footer, footer_size) };
    try t.expectError(error.SourceReadFailed, decoder.pump(target.sink()));
    try expectProgress(&decoder, legacy_start, 0, before.len + legacy.output_len, before.len, 0);
    try t.expectEqualStrings(before, output[0..before.len]);
    try legacy_support.expectHash(legacy.output_hash, output[before.len..][0..legacy.output_len]);

    input.forbidden = &.{span(0, footer)};
    input.forbidden_read = false;
    const result = try decoder.pump(target.sink());
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(Count, 3), result.data_frames);
    try t.expectEqual(@as(Count, output.len), result.output_written);
    try t.expectEqualStrings(after, output[before.len + legacy.output_len ..]);
    try expectProgress(&decoder, fixture.len, 0, output.len, output.len, 0);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
}

fn magiclessAndAddress(comptime Z: type) !void {
    const plain = "magicless";
    var fixture: common.Fixture = .{};
    common.appendMagiclessHeader(&fixture, 0x20, null, plain.len);
    common.appendRawBlock(&fixture, plain, true);
    var storage: Storage(plain.len) = .{};
    var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
    var output: [plain.len]u8 = undefined;
    var target: TrackingSink = .{ .bytes = &output };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{ .decode = .{ .format = .magicless } });

    var moved = decoder;
    try t.expectError(error.InvalidStreamState, moved.pump(target.sink()));
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);

    const result = try decoder.pump(target.sink());
    try t.expectEqual(@as(Count, fixture.len), result.input_read);
    try t.expectEqual(@as(Count, 1), result.data_frames);
    try t.expectEqualStrings(plain, &output);
    try expectProgress(&decoder, fixture.len, 0, plain.len, plain.len, 0);
}

pub fn contracts(comptime Z: type) !void {
    try sameFrameRetries(Z);
    try checksumAndLimits(Z);
    try wideRange(Z);
    try dictionaryChanges(Z);
    try legacyRetries(Z);
    try magiclessAndAddress(Z);
}
