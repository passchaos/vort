//! Block delivery and complete-element boundaries for source-to-sink decoding.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("stream_cursor_tests/common.zig");
const legacy_support = @import("../legacy/test_support.zig");
const legacy_v07 = @import("../legacy/v07_tests.zig");
const t = std.testing;

const canary: u8 = 0xa5;

const TrackingSink = struct {
    const Refusal = enum { fail, zero, excessive };

    bytes: []u8,
    base: u64 = 0,
    written: usize = 0,
    calls: usize = 0,
    finish_calls: usize = 0,
    stop_after: ?usize = null,
    refusal: Refusal = .fail,
    expected_lease: ?[]const u8 = null,
    lease_output_start: usize = 0,

    fn sink(self: *TrackingSink) byte_sink.Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 3 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *TrackingSink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != self.base + self.written or input.len == 0 or input.len > 3)
            return error.SinkWriteFailed;
        if (self.expected_lease) |lease| {
            if (self.written < self.lease_output_start) return error.SinkWriteFailed;
            const position = self.written - self.lease_output_start;
            if (position >= lease.len or input.len > lease.len - position or input.ptr != lease[position..].ptr)
                return error.SinkWriteFailed;
        }
        const stop = self.stop_after orelse self.bytes.len;
        if (self.written == stop) return switch (self.refusal) {
            .fail => error.SinkWriteFailed,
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

const WideSource = struct {
    const base: u64 = (1 << 32) + 19;

    fn source(input: *common.TrackingSource) common.byte_source.Source {
        return .{ .context = input, .len = base + input.bytes.len, .read_at = readAt, .max_read_size = 3 };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        if (offset < base or output.len > 3) return error.SourceReadFailed;
        const input: *common.TrackingSource = @ptrCast(@alignCast(raw));
        const local = input.source();
        return local.read_at(local.context, offset - base, output);
    }
};

fn span(start: usize, end: usize) common.Span {
    return .{ .offset = start, .len = end - start };
}

fn expectEvent(comptime Z: type, decoder: *Z.SourceSinkDecoder, sink: byte_sink.Sink, expected: Z.SourceSinkDecoder.BlockResult) !void {
    const actual = (try decoder.pumpNextBlock(sink)) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(expected, actual);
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

fn blocksAndElements(comptime Z: type) !void {
    const raw = "raw data";
    const rle = "zzzzz";
    const plain = raw ++ rle;
    const tail = "tail";
    const skipped = "opaque";
    const output_base: u64 = (1 << 40) + 23;
    const input_base = WideSource.base;

    var fixture: common.Fixture = .{};
    _ = common.appendSkippable(&fixture, 5, skipped);
    const frame_start = fixture.len;
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, raw, false);
    const empty_block = fixture.len;
    common.appendRawBlock(&fixture, "", false);
    const rle_block = fixture.len;
    common.appendRleBlock(&fixture, 'z', rle.len, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);
    const tail_start = fixture.len;
    common.appendDataHeader(&fixture, 0x20, null, tail.len);
    common.appendRawBlock(&fixture, "", false);
    const tail_raw = fixture.len;
    common.appendRawBlock(&fixture, tail, true);
    const stream_end = fixture.len;

    const options: Z.SourceSinkDecoder.Options = .{ .input_offset = input_base, .output_offset = output_base };
    const after_skip: Z.SourceStreamCheckpoint = .{
        .compressed_offset = input_base + frame_start,
        .skippable_frames = 1,
        .skippable_bytes = skipped.len,
    };
    var after_frame = after_skip;
    after_frame.compressed_offset = input_base + tail_start;
    after_frame.decoded_len = plain.len;
    after_frame.data_frames = 1;
    var after_tail = after_frame;
    after_tail.compressed_offset = input_base + stream_end;
    after_tail.decoded_len += tail.len;
    after_tail.data_frames += 1;

    var storage: Storage(plain.len) = .{};
    var output: [plain.len + tail.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output, .base = output_base, .stop_after = 3 };
    const sink = target.sink();
    var input: common.TrackingSource = .{
        .bytes = fixture.bytes(),
        .forbidden = &.{span(frame_start - skipped.len, stream_end)},
    };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(WideSource.source(&input), storage.workspace(Z), options);
    try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, after_skip) });
    try t.expectEqualDeep(after_skip, decoder.checkpoint());
    try t.expectEqual(@as(usize, 0), target.calls);

    input.forbidden = &.{ span(0, frame_start), span(empty_block, stream_end) };
    try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink));
    try t.expect(!input.forbidden_read);
    const partial: Z.SourceSinkDecoder.Snapshot = .{
        .next_input_offset = after_skip.compressed_offset,
        .next_output_offset = output_base + 3,
        .output_written = 3,
        .complete_output_written = 0,
        .pending_output = raw.len - 3,
        .data_frames = 0,
        .skippable_frames = 1,
        .skippable_bytes = skipped.len,
        .done = false,
    };
    try t.expectEqualDeep(partial, decoder.snapshot());
    try t.expectEqualDeep(after_skip, decoder.checkpoint());
    const paused_reads = input.calls;
    for ([_]TrackingSink.Refusal{ .zero, .excessive }) |refusal| {
        target.refusal = refusal;
        try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink));
        try t.expectEqualDeep(partial, decoder.snapshot());
        try t.expectEqualDeep(after_skip, decoder.checkpoint());
        try t.expectEqual(paused_reads, input.calls);
    }
    try t.expectEqualStrings(raw[0..3], output[0..3]);
    try t.expect(std.mem.allEqual(u8, output[3..], canary));

    target.stop_after = null;
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = after_skip.compressed_offset,
        .next_input_offset = input_base + empty_block,
        .frame_output_written = raw.len,
        .next_output_offset = output_base + raw.len,
        .block_output_written = raw.len,
        .block_count = 1,
        .last_block = false,
    } });
    try t.expectEqual(paused_reads, input.calls);
    try t.expectEqualStrings(raw, output[0..raw.len]);
    try t.expectEqualDeep(after_skip, decoder.checkpoint());

    const raw_writes = target.calls;
    input.forbidden = &.{ span(0, empty_block), span(rle_block, stream_end) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = after_skip.compressed_offset,
        .next_input_offset = input_base + rle_block,
        .frame_output_written = raw.len,
        .next_output_offset = output_base + raw.len,
        .block_output_written = 0,
        .block_count = 2,
        .last_block = false,
    } });
    try t.expectEqual(raw_writes, target.calls);
    try t.expect(std.mem.allEqual(u8, output[raw.len..], canary));
    try t.expectEqualDeep(after_skip, decoder.checkpoint());

    input.forbidden = &.{ span(0, rle_block), span(footer, stream_end) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = after_skip.compressed_offset,
        .next_input_offset = input_base + footer,
        .frame_output_written = plain.len,
        .next_output_offset = output_base + plain.len,
        .block_output_written = rle.len,
        .block_count = 3,
        .last_block = true,
    } });
    try t.expect(!input.forbidden_read);
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqualDeep(after_skip, decoder.checkpoint());

    const frame_writes = target.calls;
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
    try t.expect(input.forbidden_read);
    try t.expectEqualDeep(after_skip, decoder.checkpoint());
    input.forbidden_read = false;
    input.forbidden = &.{ span(0, footer), span(tail_start, stream_end) };
    try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, after_frame) });
    try t.expectEqualDeep(after_frame, decoder.checkpoint());
    try t.expectEqual(frame_writes, target.calls);

    input.forbidden = &.{ span(0, tail_start), span(tail_raw, stream_end) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = after_frame.compressed_offset,
        .next_input_offset = input_base + tail_raw,
        .frame_output_written = 0,
        .next_output_offset = output_base + plain.len,
        .block_output_written = 0,
        .block_count = 1,
        .last_block = false,
    } });
    try t.expectEqual(frame_writes, target.calls);
    try t.expectEqualDeep(after_frame, decoder.checkpoint());

    input.forbidden = &.{span(0, tail_raw)};
    const last = (try decoder.pumpNext(sink)) orelse return error.TestUnexpectedResult;
    try t.expectEqualDeep(resultAt(Z, options, after_tail), last);
    try t.expectEqualDeep(after_tail, decoder.checkpoint());
    try t.expectEqualStrings(plain ++ tail, output[0..target.written]);
    try t.expectEqual(canary, output[plain.len + tail.len]);

    const final_reads = input.calls;
    const final_writes = target.calls;
    try t.expectEqual(@as(?Z.SourceSinkDecoder.BlockResult, null), try decoder.pumpNextBlock(sink));
    try t.expectEqual(@as(?Z.SourceSinkDecoder.BlockResult, null), try decoder.pumpNextBlock(sink));
    try t.expectEqualDeep(last, try decoder.pump(sink));
    try t.expect(decoder.snapshot().done);
    try t.expect(!input.forbidden_read);
    try t.expectEqual(final_reads, input.calls);
    try t.expectEqual(final_writes, target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
}

fn historyLeases(comptime Z: type) !void {
    const first = "123wxyz";
    const last = "wxyzwxy";
    const plain = first ++ last;
    // One sequence, no literals, RLE tables LL=0, OF=2, ML=4. Copy seven
    // bytes at distance four, starting in the first block and overlapping.
    const compressed = "\x00\x01\x54\x00\x02\x04\x07";
    const lanes = [_]struct { pledged: bool, block_max: usize, second_in_history: bool }{
        .{ .pledged = true, .block_max = compressed.len, .second_in_history = true },
        .{ .pledged = true, .block_max = compressed.len + 1, .second_in_history = false },
        .{ .pledged = false, .block_max = compressed.len, .second_in_history = false },
    };
    for (lanes) |lane| {
        const pledged = lane.pledged;
        const options: Z.SourceSinkDecoder.Options = .{
            .decode = .{ .max_block_size = lane.block_max },
            .history_as_output = true,
        };
        var fixture: common.Fixture = .{};
        if (pledged)
            common.appendDataHeader(&fixture, 0x24, null, plain.len)
        else
            common.appendDataHeader(&fixture, 0x04, 0, null);
        common.appendRawBlock(&fixture, first, false);
        const second = fixture.len;
        common.appendBlockHeader(&fixture, 2, compressed.len, true);
        fixture.appendSlice(compressed);
        const footer = fixture.len;
        common.appendChecksum(&fixture, plain);

        var storage: Storage(1024) = .{ .history = @splat(canary) };
        var workspace = storage.workspace(Z);
        if (pledged) workspace.history = workspace.history[0..plain.len];
        workspace.staging = workspace.staging[0..lane.block_max];
        var output: [plain.len + 1]u8 = @splat(canary);
        var target: TrackingSink = .{
            .bytes = &output,
            .expected_lease = if (pledged) workspace.history[0..first.len] else workspace.staging,
        };
        const sink = target.sink();
        var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(second, fixture.len)} };
        var source = input.source();
        source.max_read_size = 1;
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.init(source, workspace, options);
        const start: Z.SourceStreamCheckpoint = .{ .compressed_offset = 0 };

        try expectEvent(Z, &decoder, sink, .{ .block = .{
            .frame_input_offset = 0,
            .next_input_offset = second,
            .frame_output_written = first.len,
            .next_output_offset = first.len,
            .block_output_written = first.len,
            .block_count = 1,
            .last_block = false,
        } });
        try t.expect(!input.forbidden_read);
        try t.expectEqualDeep(start, decoder.checkpoint());
        try t.expectEqualStrings(first, output[0..first.len]);
        try t.expectEqualStrings(first, storage.history[0..first.len]);
        try t.expect(std.mem.allEqual(u8, output[first.len..], canary));

        // Reject the final sequence byte, after the second block header and
        // some of its payload have been read. No new bytes reach the sink.
        const first_writes = target.calls;
        const first_reads = input.bytes_returned;
        var expected: Z.SourceSinkDecoder.Snapshot = .{
            .next_input_offset = 0,
            .next_output_offset = first.len,
            .output_written = first.len,
            .complete_output_written = 0,
            .pending_output = 0,
            .data_frames = 0,
            .skippable_frames = 0,
            .skippable_bytes = 0,
            .done = false,
        };
        input.forbidden = &.{ span(0, second), span(footer - 1, fixture.len) };
        try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
        try t.expect(input.forbidden_read);
        try t.expect(input.bytes_returned > first_reads + 3);
        try t.expectEqual(first_writes, target.calls);
        try t.expectEqualDeep(expected, decoder.snapshot());
        try t.expectEqualDeep(start, decoder.checkpoint());
        try t.expectEqualStrings(first, storage.history[0..first.len]);
        try t.expect(std.mem.allEqual(u8, output[first.len..], canary));

        input.forbidden_read = false;
        input.forbidden = &.{ span(0, second), span(footer, fixture.len) };
        target.expected_lease = if (lane.second_in_history) workspace.history[first.len..plain.len] else workspace.staging;
        target.lease_output_start = first.len;
        const paused = first.len + 3;
        target.stop_after = paused;
        try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink));
        expected.next_output_offset = paused;
        expected.output_written = paused;
        expected.pending_output = plain.len - paused;
        try t.expect(!input.forbidden_read);
        try t.expectEqualDeep(expected, decoder.snapshot());
        try t.expectEqualDeep(start, decoder.checkpoint());
        try t.expectEqualStrings(plain[0..paused], output[0..paused]);
        try t.expect(std.mem.allEqual(u8, output[paused..], canary));

        // A short arena tail returns to staging and retains the committed
        // prefix. Staging leases on the terminal block leave history alone.
        const retained = if (lane.second_in_history) plain.len else first.len;
        try t.expectEqualStrings(plain[0..retained], storage.history[0..retained]);
        try t.expect(std.mem.allEqual(u8, storage.history[retained..], canary));
        const paused_reads = input.calls;
        input.forbidden = &.{span(0, fixture.len)};
        target.stop_after = null;
        try expectEvent(Z, &decoder, sink, .{ .block = .{
            .frame_input_offset = 0,
            .next_input_offset = footer,
            .frame_output_written = plain.len,
            .next_output_offset = plain.len,
            .block_output_written = last.len,
            .block_count = 2,
            .last_block = true,
        } });
        try t.expectEqual(paused_reads, input.calls);
        try t.expect(!input.forbidden_read);
        try t.expectEqualDeep(start, decoder.checkpoint());
        try t.expectEqualStrings(plain, output[0..plain.len]);

        const frame_writes = target.calls;
        const footer_reads = input.bytes_returned;
        input.forbidden = &.{ span(0, footer), span(fixture.len - 1, fixture.len) };
        try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
        try t.expectEqual(footer_reads + 3, input.bytes_returned);
        expected.next_output_offset = plain.len;
        expected.output_written = plain.len;
        expected.pending_output = 0;
        try t.expect(input.forbidden_read);
        try t.expectEqualDeep(expected, decoder.snapshot());
        try t.expectEqualDeep(start, decoder.checkpoint());
        try t.expectEqual(frame_writes, target.calls);

        input.forbidden_read = false;
        input.forbidden = &.{span(0, footer)};
        const completed: Z.SourceStreamCheckpoint = .{ .compressed_offset = fixture.len, .decoded_len = plain.len, .data_frames = 1 };
        try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, completed) });
        try t.expectEqualDeep(completed, decoder.checkpoint());
        try t.expectEqual(@as(?Z.SourceSinkDecoder.BlockResult, null), try decoder.pumpNextBlock(sink));
        try t.expect(decoder.snapshot().done);
        try t.expectEqual(frame_writes, target.calls);
        try t.expectEqual(@as(usize, 0), target.finish_calls);
        try t.expect(!input.forbidden_read);
        try t.expectEqual(canary, output[plain.len]);
        try t.expectEqualStrings(plain[0..retained], storage.history[0..retained]);
        try t.expect(std.mem.allEqual(u8, storage.history[retained..], canary));
    }
}

fn checksumFailure(comptime Z: type) !void {
    const plain = "sum";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, plain, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);
    fixture.storage[footer] ^= 1;

    var storage: Storage(plain.len) = .{};
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    const sink = target.sink();
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(footer, fixture.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(input.source(), storage.workspace(Z), .{});
    const checkpoint = decoder.checkpoint();
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = footer,
        .frame_output_written = plain.len,
        .next_output_offset = plain.len,
        .block_output_written = plain.len,
        .block_count = 1,
        .last_block = true,
    } });
    try t.expect(!input.forbidden_read);
    try t.expectEqualStrings(plain, &output);

    input.forbidden = &.{span(0, footer)};
    const writes = target.calls;
    try t.expectError(error.ChecksumMismatch, decoder.pumpNextBlock(sink));
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    const failed = decoder.snapshot();
    try t.expectEqual(@as(u64, plain.len), failed.output_written);
    try t.expectEqual(@as(u64, 0), failed.complete_output_written);
    try t.expectEqual(@as(usize, 0), failed.pending_output);
    try t.expect(!failed.done);
    const reads = input.calls;
    try t.expectError(error.ChecksumMismatch, decoder.pumpNextBlock(sink));
    try t.expectError(error.ChecksumMismatch, decoder.pumpNext(sink));
    try t.expectError(error.ChecksumMismatch, decoder.pump(sink));
    try t.expectEqualDeep(failed, decoder.snapshot());
    try t.expectEqual(writes, target.calls);
    try t.expectEqual(reads, input.calls);
    try t.expect(!input.forbidden_read);
}

fn ignoredChecksumRetry(comptime Z: type) !void {
    const plain = "ignored checksum";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, plain, true);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);
    fixture.storage[fixture.len - 1] ^= 1;

    var storage: Storage(plain.len) = .{};
    var output: [plain.len + 1]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    const sink = target.sink();
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(footer, fixture.len)} };
    var source = input.source();
    source.max_read_size = 1;
    const options: Z.SourceSinkDecoder.Options = .{ .decode = .{ .ignore_checksum = true } };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(source, storage.workspace(Z), options);
    const checkpoint = decoder.checkpoint();
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = footer,
        .frame_output_written = plain.len,
        .next_output_offset = plain.len,
        .block_output_written = plain.len,
        .block_count = 1,
        .last_block = true,
    } });
    try t.expect(!input.forbidden_read);

    // The final footer byte can fail after the other three have been read.
    // Both errors leave the published block in place without completing the frame.
    input.forbidden = &.{span(0, footer)};
    const pending = decoder.snapshot();
    try t.expectEqualDeep(Z.SourceSinkDecoder.Snapshot{
        .next_input_offset = 0,
        .next_output_offset = plain.len,
        .output_written = plain.len,
        .complete_output_written = 0,
        .pending_output = 0,
        .data_frames = 0,
        .skippable_frames = 0,
        .skippable_bytes = 0,
        .done = false,
    }, pending);
    const writes = target.calls;
    for ([_]common.Mode{ .fail, .zero }, [_]anyerror{ error.SourceReadFailed, error.TruncatedFrame }) |mode, err| {
        const read = input.bytes_returned;
        input.mode = mode;
        input.fault_call = input.calls + 4;
        try t.expectError(err, decoder.pumpNextBlock(sink));
        try t.expectEqual(read + 3, input.bytes_returned);
        try t.expectEqualDeep(pending, decoder.snapshot());
        try t.expectEqualDeep(checkpoint, decoder.checkpoint());
        try t.expectEqual(writes, target.calls);
        try t.expect(!input.forbidden_read);
    }

    input.clearFault();
    const read = input.bytes_returned;
    const completed: Z.SourceStreamCheckpoint = .{ .compressed_offset = fixture.len, .decoded_len = plain.len, .data_frames = 1 };
    try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, completed) });
    try t.expectEqual(read + 4, input.bytes_returned);
    try t.expectEqualDeep(completed, decoder.checkpoint());
    try t.expectEqual(@as(u64, plain.len), decoder.snapshot().complete_output_written);
    try t.expectEqual(writes, target.calls);
    try t.expect(!input.forbidden_read);
    try t.expectEqualStrings(plain, output[0..plain.len]);
    try t.expectEqual(canary, output[plain.len]);
}

fn verifiedModeRejection(comptime Z: type) !void {
    const plain = "verified";
    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, plain, true);
    common.appendChecksum(&fixture, plain);

    var storage: Storage(plain.len) = .{};
    var scratch: [plain.len]u8 = @splat(canary);
    var output: [plain.len]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = &output };
    const sink = target.sink();
    var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.initVerified(input.source(), storage.workspace(Z), &scratch, .{});
    const before = decoder.snapshot();
    try t.expectError(error.InvalidStreamState, decoder.pumpNextBlock(sink));
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), target.calls);
    try t.expectEqual(@as(usize, 0), target.finish_calls);
    try t.expect(std.mem.allEqual(u8, &scratch, canary));
    try t.expect(std.mem.allEqual(u8, &output, canary));
    const completed = (try decoder.pumpNext(sink)) orelse return error.TestUnexpectedResult;
    try t.expectEqual(@as(u64, plain.len), completed.output_written);
    try t.expectEqualStrings(plain, &output);
}

fn legacyBlock(comptime Z: type) !void {
    const fixture = legacy_v07.fixtures[0];
    const original = try legacy_support.decodeHex(fixture.name ++ ".frame.hex");
    defer t.allocator.free(original);
    // Version 0.7 permits an empty raw block before its separate end mark.
    const empty_raw = "\x40\x00\x00";
    const empty_offset = original.len - 3;
    const wire = try t.allocator.alloc(u8, original.len + empty_raw.len);
    defer t.allocator.free(wire);
    @memcpy(wire[0..empty_offset], original[0..empty_offset]);
    const end_mark = empty_offset + empty_raw.len;
    @memcpy(wire[empty_offset..end_mark], empty_raw);
    @memcpy(wire[end_mark..], original[empty_offset..]);

    var storage: Storage(259) = .{};
    var workspace = storage.workspace(Z);
    workspace.legacy = try t.allocator.alignedAlloc(u8, Z.SourceFrameLegacyWorkspaceAlignment, Z.SourceFrameLegacyWorkspaceLen());
    defer t.allocator.free(workspace.legacy);
    var output: [fixture.output_len]u8 = undefined;
    var target: TrackingSink = .{ .bytes = &output };
    const sink = target.sink();
    var input: common.TrackingSource = .{ .bytes = wire, .forbidden = &.{span(empty_offset, wire.len)} };
    var decoder: Z.SourceSinkDecoder = undefined;
    const options: Z.SourceSinkDecoder.Options = .{ .decode = .{ .max_block_size = 256 } };
    try decoder.init(input.source(), workspace, options);
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = empty_offset,
        .frame_output_written = fixture.output_len,
        .next_output_offset = fixture.output_len,
        .block_output_written = fixture.output_len,
        .block_count = 1,
        .last_block = null,
    } });
    try t.expect(!input.forbidden_read);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{ .compressed_offset = 0 }, decoder.checkpoint());
    try legacy_support.expectHash(fixture.output_hash, &output);

    const writes = target.calls;
    input.forbidden = &.{ span(0, empty_offset), span(end_mark, wire.len) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = end_mark,
        .frame_output_written = fixture.output_len,
        .next_output_offset = fixture.output_len,
        .block_output_written = 0,
        .block_count = 2,
        .last_block = null,
    } });
    try t.expect(!input.forbidden_read);
    try t.expectEqual(writes, target.calls);
    try t.expectEqualDeep(Z.SourceStreamCheckpoint{ .compressed_offset = 0 }, decoder.checkpoint());

    input.forbidden = &.{span(0, end_mark)};
    const end: Z.SourceStreamCheckpoint = .{ .compressed_offset = wire.len, .decoded_len = fixture.output_len, .data_frames = 1 };
    try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, end) });
    try t.expectEqualDeep(end, decoder.checkpoint());
    try t.expectEqual(writes, target.calls);
}

pub fn contracts(comptime Z: type) !void {
    try blocksAndElements(Z);
    try historyLeases(Z);
    try checksumFailure(Z);
    try ignoredChecksumRetry(Z);
    try verifiedModeRejection(Z);
    try legacyBlock(Z);
}
