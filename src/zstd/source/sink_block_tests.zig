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

fn wrappingHistoryLeases(comptime Z: type) !void {
    const window = 1024;
    const block_max = 512;
    const history_len = window + 2 * block_max;
    const window_match = "W1nd0wM@tch!";
    const raw_prefix = "abc123zxyDEF";
    // One sequence with RLE tables. Both have LL=0. OF=10, ML=9 copies
    // 12 bytes at distance 1024. OF=4, ML=21 copies 24 at distance 16.
    const match_window = "\x00\x01\x54\x00\x0a\x09\x03\x04";
    const match_crossing = "\x00\x01\x54\x00\x04\x15\x13";
    const crossing_end = window_match.len + 24;
    const blocks = [_]struct {
        plain: []const u8,
        kind: u2 = 0,
        wire: ?[]const u8 = null,
        history_offset: usize,
    }{
        .{ .plain = "A" ** block_max, .kind = 1, .wire = "A", .history_offset = 0 },
        .{ .plain = "B" ** 256 ++ window_match ++ "B" ** 244, .history_offset = block_max },
        .{ .plain = "C" ** block_max, .kind = 1, .wire = "C", .history_offset = 2 * block_max },
        .{ .plain = "-" ** 252 ++ "wxyz", .history_offset = 3 * block_max },
        // The tail still has 256 bytes. This short block wraps because the
        // reservation requires all 512. Its match starts at the oldest byte.
        .{ .plain = window_match, .kind = 2, .wire = match_window, .history_offset = 0 },
        // Read four bytes from the prior suffix, the entire new prefix, then
        // eight bytes from this block's own output.
        .{ .plain = "wxyz" ++ window_match ++ "wxyz" ++ window_match[0..4], .kind = 2, .wire = match_crossing, .history_offset = window_match.len },
        .{ .plain = "d" ** block_max, .kind = 1, .wire = "d", .history_offset = crossing_end },
        .{ .plain = "e" ** block_max, .kind = 1, .wire = "e", .history_offset = crossing_end + block_max },
        .{ .plain = "f" ** 508 ++ "QRST", .history_offset = crossing_end + 2 * block_max },
        .{ .plain = raw_prefix, .history_offset = 0 },
        .{ .plain = "QRST" ++ raw_prefix ++ "QRST" ++ raw_prefix[0..4], .kind = 2, .wire = match_crossing, .history_offset = raw_prefix.len },
        .{ .plain = "e" ** 12, .kind = 2, .wire = match_window, .history_offset = crossing_end },
    };
    const plain = comptime blk: {
        var bytes: []const u8 = "";
        for (blocks) |block| bytes = bytes ++ block.plain;
        break :blk bytes;
    };
    const options: Z.SourceSinkDecoder.Options = .{
        .decode = .{ .max_block_size = block_max },
        .history_as_output = true,
    };

    for ([_]bool{ false, true }) |pledged| {
        var fixture: common.Fixture = .{};
        common.appendDataHeader(&fixture, if (pledged) 0x44 else 0x04, 0, if (pledged) plain.len else null);
        var wire_offsets: [blocks.len + 1]usize = undefined;
        for (blocks, 0..) |block, index| {
            wire_offsets[index] = fixture.len;
            const wire = block.wire orelse block.plain;
            const declared_len = if (block.kind == 1) block.plain.len else wire.len;
            common.appendBlockHeader(&fixture, block.kind, declared_len, index == blocks.len - 1);
            fixture.appendSlice(wire);
        }
        const footer = fixture.len;
        wire_offsets[blocks.len] = footer;
        common.appendChecksum(&fixture, plain);
        const forbid_all = [_]common.Span{span(0, fixture.len)};

        for ([_]bool{ true, false }) |direct| {
            const capacity: usize = if (direct) history_len else history_len - 1;
            errdefer std.debug.print("history wrap, pledged={}, capacity={d}\n", .{ pledged, capacity });
            var storage: Storage(history_len + 2) = .{ .history = @splat(canary), .staging = @splat(canary) };
            var workspace = storage.workspace(Z);
            workspace.history = storage.history[1..][0..capacity];
            workspace.staging = storage.staging[1..][0..block_max];
            var output: [plain.len + 2]u8 = @splat(canary);
            var target: TrackingSink = .{ .bytes = output[1..][0..plain.len] };
            const sink = target.sink();
            var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
            var source = input.source();
            source.max_read_size = 1;
            var decoder: Z.SourceSinkDecoder = undefined;
            try decoder.init(source, workspace, options);
            const start = decoder.checkpoint();

            for (blocks, 0..) |block, index| {
                errdefer std.debug.print("history wrap block {d}\n", .{index});
                const before = target.written;
                const end = before + block.plain.len;
                const read_start = if (index == 0) 0 else wire_offsets[index];
                const wire_end = wire_offsets[index + 1];
                const forbid_outside_block = [_]common.Span{ span(0, read_start), span(wire_end, fixture.len) };
                input.forbidden = &forbid_outside_block;
                target.expected_lease = if (direct) workspace.history[block.history_offset..][0..block.plain.len] else workspace.staging;
                target.lease_output_start = before;
                target.stop_after = null;
                var paused_reads: ?usize = null;

                if (index != 0 and block.history_offset == 0) {
                    // Fail on the final payload byte at each wrap. The raw
                    // block has already written tentative output into the lease.
                    const without_last_byte = [_]common.Span{ span(0, read_start), span(wire_end - 1, fixture.len) };
                    input.forbidden = &without_last_byte;
                    var expected = decoder.snapshot();
                    const writes = target.calls;
                    const read = input.bytes_returned;
                    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
                    try t.expect(input.forbidden_read);
                    try t.expect(input.bytes_returned > read + 3);
                    try t.expectEqual(writes, target.calls);
                    try t.expectEqualDeep(expected, decoder.snapshot());
                    try t.expectEqualDeep(start, decoder.checkpoint());
                    try t.expect(std.mem.allEqual(u8, output[1 + before ..], canary));

                    const previous = blocks[index - 1];
                    const old_head = previous.history_offset + previous.plain.len;
                    const suffix = if (direct) workspace.history[old_head - window .. old_head] else &.{};
                    if (direct) try t.expectEqualSlices(u8, plain[before - window .. before], suffix);

                    input.forbidden_read = false;
                    input.forbidden = &forbid_outside_block;
                    target.stop_after = before + 5;
                    target.refusal = .fail;
                    try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink));
                    expected.output_written += 5;
                    expected.next_output_offset += 5;
                    expected.pending_output = block.plain.len - 5;
                    try t.expectEqualDeep(expected, decoder.snapshot());
                    try t.expectEqualDeep(start, decoder.checkpoint());
                    try t.expectEqualSlices(u8, block.plain[0..5], target.bytes[before..][0..5]);
                    try t.expect(std.mem.allEqual(u8, output[1 + before + 5 ..], canary));
                    if (direct) try t.expectEqualSlices(u8, plain[before - window .. before], suffix);
                    try t.expect(!input.forbidden_read);

                    paused_reads = input.calls;
                    input.forbidden = &forbid_all;
                    target.refusal = .zero;
                    try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink));
                    try t.expectEqualDeep(expected, decoder.snapshot());
                    try t.expectEqualDeep(start, decoder.checkpoint());
                    target.stop_after = null;
                }

                try expectEvent(Z, &decoder, sink, .{ .block = .{
                    .frame_input_offset = 0,
                    .next_input_offset = wire_end,
                    .frame_output_written = end,
                    .next_output_offset = end,
                    .block_output_written = block.plain.len,
                    .block_count = index + 1,
                    .last_block = index == blocks.len - 1,
                } });
                if (paused_reads) |calls| try t.expectEqual(calls, input.calls);
                try t.expect(!input.forbidden_read);
                try t.expectEqualDeep(start, decoder.checkpoint());
                try t.expectEqualSlices(u8, block.plain, target.bytes[before..end]);
                try t.expectEqual(canary, output[end + 1]);
            }

            const writes = target.calls;
            input.forbidden = &.{span(0, footer)};
            const complete: Z.SourceStreamCheckpoint = .{ .compressed_offset = fixture.len, .decoded_len = plain.len, .data_frames = 1 };
            try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, complete) });
            try t.expectEqualDeep(complete, decoder.checkpoint());
            try t.expectEqual(@as(?Z.SourceSinkDecoder.BlockResult, null), try decoder.pumpNextBlock(sink));
            try t.expectEqual(writes, target.calls);
            try t.expectEqual(@as(usize, 0), target.finish_calls);
            try t.expect(!input.forbidden_read);
            try t.expectEqualSlices(u8, plain, target.bytes);
            try t.expectEqual(canary, output[0]);
            try t.expectEqual(canary, output[output.len - 1]);
            try t.expectEqual(canary, storage.history[0]);
            try t.expect(std.mem.allEqual(u8, storage.history[1 + capacity ..], canary));
            try t.expectEqual(canary, storage.staging[0]);
            try t.expect(std.mem.allEqual(u8, storage.staging[1 + block_max ..], canary));
            if (direct) try t.expect(std.mem.allEqual(u8, workspace.staging, canary));
        }
    }
}

const RawLiteralSequenceBlock = struct {
    const page_len = @import("literal_stream.zig").minimum_page_len;
    const first_literals = "0123456789abcdefghij";
    const second_literals = "KLMNOPQRSTUVWXYZ@#$%";
    const literals = first_literals ++ second_literals;

    fn append(fixture: *common.Fixture, supplied: []const u8, sequences: []const u8, last: bool) usize {
        common.appendBlockHeader(fixture, 2, 2 + supplied.len + sequences.len, last);
        fixture.appendLittle((@as(u64, supplied.len) << 4) | 4, 2);
        const literals_start = fixture.len;
        fixture.appendSlice(supplied);
        fixture.appendSlice(sequences);
        return literals_start;
    }
};

fn wrappingLiteralAndLimitErrors(comptime Z: type) !void {
    const window = 1024;
    const block_max = 512;
    const history_len = window + 2 * block_max;
    const page_len = RawLiteralSequenceBlock.page_len;
    const seed = "a" ** block_max ++ "b" ** block_max ++ "c" ** block_max ++ "d" ** (block_max / 2);
    const first_literals = RawLiteralSequenceBlock.first_literals;
    const second_literals = RawLiteralSequenceBlock.second_literals;
    const literals = RawLiteralSequenceBlock.literals;
    const first = first_literals ++ "ghi";
    const packed_plain = first ++ second_literals ++ "@#$";
    const plain = seed ++ packed_plain;
    // Both sequences use RLE tables: LL=18 selects 20 literals, OF=2
    // selects distance four, and ML=0 selects a three-byte match.
    const sequences = "\x02\x54\x12\x02\x00\x76";
    const Scenario = enum { read_retry, cap, malformed_ll };

    for ([_]Scenario{ .read_retry, .cap, .malformed_ll }) |scenario| {
        var fixture: common.Fixture = .{};
        common.appendDataHeader(&fixture, 0x04, 0, null);
        for ([_]u8{ 'a', 'b', 'c' }) |value| common.appendRleBlock(&fixture, value, block_max, false);
        common.appendRleBlock(&fixture, 'd', block_max / 2, false);
        const compressed = fixture.len;
        const supplied = literals[0 .. literals.len - @as(usize, @intFromBool(scenario == .malformed_ll))];
        const literals_start = RawLiteralSequenceBlock.append(&fixture, supplied, sequences, true);
        const footer = fixture.len;
        common.appendChecksum(&fixture, plain);

        // The first run has consumed 20 literals and the first match has
        // completed. The next run drains the resident page before refilling.
        const refill = literals_start + 3 * page_len;
        const prefix = first ++ second_literals[0 .. 3 * page_len - first_literals.len];
        const fault_at = refill + 2;
        const confined = [_]common.Span{ span(0, compressed), span(footer, fixture.len) };

        for ([_]bool{ true, false }) |direct| {
            errdefer std.debug.print("wrapped literals, scenario={s}, direct={}\n", .{ @tagName(scenario), direct });
            var storage: Storage(history_len) = .{ .history = @splat(canary), .staging = @splat(canary) };
            var workspace = storage.workspace(Z);
            workspace.history = workspace.history[0 .. history_len - @as(usize, @intFromBool(!direct))];
            workspace.staging = workspace.staging[0..block_max];
            workspace.literal_page = workspace.literal_page[0..page_len];
            const reservation = if (direct) workspace.history[0..block_max] else workspace.staging;
            var output: [plain.len + 1]u8 = @splat(canary);
            var target: TrackingSink = .{ .bytes = output[0..plain.len] };
            const sink = target.sink();
            var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
            var source = input.source();
            source.max_read_size = 1;
            var options: Z.SourceSinkDecoder.Options = .{
                .decode = .{ .max_block_size = block_max },
                .history_as_output = true,
            };
            if (scenario != .read_retry) options.decode.frame_decoded_max = plain.len - 1;
            var decoder: Z.SourceSinkDecoder = undefined;
            try decoder.init(source, workspace, options);
            const checkpoint = decoder.checkpoint();
            for (0..4) |_| {
                const event = (try decoder.pumpNextBlock(sink)) orelse return error.TestUnexpectedResult;
                try t.expect(event == .block);
            }
            try t.expectEqual(seed.len, target.written);
            try t.expectEqualSlices(u8, seed, output[0..seed.len]);
            const before = decoder.snapshot();
            const writes = target.calls;
            target.expected_lease = reservation;
            target.lease_output_start = seed.len;

            if (scenario != .read_retry) {
                // Both the valid and malformed second sequences exceed the
                // remaining quota. Neither may start another literal page.
                input.forbidden = &.{ confined[0], span(refill, literals_start + supplied.len), confined[1] };
                const expected = if (scenario == .cap) error.OutputLimitExceeded else error.CorruptFrame;
                try t.expectError(expected, decoder.pumpNextBlock(sink));
                try t.expectEqualSlices(u8, first, reservation[0..first.len]);
                const reads = input.calls;
                try t.expectError(expected, decoder.pumpNextBlock(sink));
                try t.expectEqual(reads, input.calls);
                try t.expect(!input.forbidden_read);
                try t.expectEqualDeep(before, decoder.snapshot());
                try t.expectEqualDeep(checkpoint, decoder.checkpoint());
                try t.expectEqual(writes, target.calls);
                try t.expect(std.mem.allEqual(u8, output[seed.len..], canary));
                continue;
            }

            input.forbidden = &.{ confined[0], span(fault_at, fault_at + 1), confined[1] };
            const start_calls = input.calls;
            const start_bytes = input.bytes_returned;
            try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
            try t.expect(input.forbidden_read);
            try t.expectEqualSlices(u8, prefix, reservation[0..prefix.len]);
            try t.expectEqualDeep(before, decoder.snapshot());
            try t.expectEqualDeep(checkpoint, decoder.checkpoint());
            try t.expectEqual(writes, target.calls);
            try t.expect(std.mem.allEqual(u8, output[seed.len..], canary));
            if (direct) try t.expectEqualSlices(u8, seed[seed.len - window ..], workspace.history[seed.len - window .. seed.len]);

            // Repeat the same offset with a zero read. It must report
            // TruncatedFrame and leave exactly the same retryable state.
            const fault_call = input.calls - start_calls;
            const fault_bytes = input.bytes_returned - start_bytes;
            const truncated_bytes = input.bytes_returned;
            input.forbidden_read = false;
            input.forbidden = &confined;
            input.mode = .zero;
            input.fault_call = input.calls + fault_call;
            try t.expectError(error.TruncatedFrame, decoder.pumpNextBlock(sink));
            try t.expectEqual(truncated_bytes + fault_bytes, input.bytes_returned);
            try t.expectEqualSlices(u8, prefix, reservation[0..prefix.len]);
            try t.expectEqualDeep(before, decoder.snapshot());
            try t.expectEqualDeep(checkpoint, decoder.checkpoint());
            try t.expectEqual(writes, target.calls);
            try t.expect(!input.forbidden_read);
            try t.expect(std.mem.allEqual(u8, output[seed.len..], canary));
            if (direct) try t.expectEqualSlices(u8, seed[seed.len - window ..], workspace.history[seed.len - window .. seed.len]);

            input.clearFault();
            try expectEvent(Z, &decoder, sink, .{ .block = .{
                .frame_input_offset = 0,
                .next_input_offset = footer,
                .frame_output_written = plain.len,
                .next_output_offset = plain.len,
                .block_output_written = packed_plain.len,
                .block_count = 5,
                .last_block = true,
            } });
            try t.expectEqualDeep(checkpoint, decoder.checkpoint());
            try t.expectEqualSlices(u8, plain, output[0..plain.len]);
            try t.expectEqual(canary, output[plain.len]);
            input.forbidden = &.{span(0, footer)};
            const complete: Z.SourceStreamCheckpoint = .{ .compressed_offset = fixture.len, .decoded_len = plain.len, .data_frames = 1 };
            try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, complete) });
            try t.expectEqualDeep(complete, decoder.checkpoint());
            try t.expect(!input.forbidden_read);
        }
    }
}

fn wrappedContiguousMatchRespectsWindow(comptime Z: type) !void {
    const window = 1024;
    const block_max = 512;
    const history_len = window + 2 * block_max;
    const prefix = "A" ** block_max ++ "B" ** block_max ++ "C";
    const distance_1024 = "\x00\x01\x54\x00\x0a\x09\x03\x04";
    const distance_1025 = "\x00\x01\x54\x00\x0a\x09\x04\x04";
    const plain = prefix ++ "A" ** 12;

    for ([_][]const u8{ distance_1024, distance_1025 }) |sequence| {
        var fixture: common.Fixture = .{};
        common.appendDataHeader(&fixture, 0, 0, null);
        common.appendRleBlock(&fixture, 'A', block_max, false);
        common.appendRleBlock(&fixture, 'B', block_max, false);
        common.appendRawBlock(&fixture, "C", false);
        common.appendBlockHeader(&fixture, 2, sequence.len, true);
        fixture.appendSlice(sequence);

        var storage: Storage(history_len) = .{ .history = @splat(canary), .staging = @splat(canary) };
        var workspace = storage.workspace(Z);
        workspace.staging = workspace.staging[0..block_max];
        var output: [plain.len + 1]u8 = @splat(canary);
        var target: TrackingSink = .{ .bytes = output[0..plain.len] };
        var input: common.TrackingSource = .{ .bytes = fixture.bytes() };
        var source_view = input.source();
        source_view.max_read_size = 1;
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.init(source_view, workspace, .{
            .decode = .{ .max_block_size = block_max },
            .history_as_output = true,
        });

        for (0..3) |_| {
            const event = (try decoder.pumpNextBlock(target.sink())) orelse return error.TestUnexpectedResult;
            try t.expect(event == .block);
        }
        const before = decoder.snapshot();
        try t.expectEqual(@as(usize, prefix.len), target.written);
        try t.expectEqualStrings(prefix, storage.history[0..prefix.len]);
        if (std.mem.eql(u8, sequence, distance_1024)) {
            _ = try decoder.pump(target.sink());
            try t.expectEqualStrings(plain, target.bytes);
        } else {
            try t.expectError(error.InvalidMatch, decoder.pumpNextBlock(target.sink()));
            try t.expectEqualDeep(before, decoder.snapshot());
            try t.expectEqual(@as(usize, prefix.len), target.written);
            try t.expect(std.mem.allEqual(u8, storage.history[prefix.len..], canary));
            try t.expect(std.mem.allEqual(u8, output[prefix.len..], canary));
        }
        try t.expectEqual(canary, output[plain.len]);
        try t.expect(std.mem.allEqual(u8, storage.staging[0..], canary));
    }
}

fn stagedBlockCapWithOversizedWorkspace(comptime Z: type) !void {
    const raw = RawLiteralSequenceBlock;
    const match_len = 493;
    const first = raw.first_literals ++ ("ghij" ** ((match_len + 3) / 4))[0..match_len];
    const decoded_len = first.len * 2;
    // Both sequences consume 20 raw literals and match 493 bytes at
    // distance four. The wire fits every configured block size below.
    const sequences = "\x02\x54\x12\x02\x2c\xd4\xa7\x7e";
    const lanes = [_]struct {
        window_descriptor: u8,
        block_max: usize,
        expected: anyerror,
    }{
        // A 2 KiB wire limit leaves only the configured limit in force.
        .{ .window_descriptor = 0x08, .block_max = decoded_len - 1, .expected = error.OutputLimitExceeded },
        // A 1 KiB wire limit wins independently and when both caps are exceeded.
        .{ .window_descriptor = 0x00, .block_max = decoded_len, .expected = error.CorruptFrame },
        .{ .window_descriptor = 0x00, .block_max = decoded_len - 1, .expected = error.CorruptFrame },
    };
    for (lanes) |lane| {
        var fixture: common.Fixture = .{};
        common.appendDataHeader(&fixture, 0, lane.window_descriptor, null);
        const literals_start = raw.append(&fixture, raw.literals, sequences, true);
        // The first sequence loads three pages of literals. Reject any
        // refill from the second sequence after it exceeds the cap.
        const forbidden = [_]common.Span{span(literals_start + 3 * raw.page_len, literals_start + raw.literals.len)};
        var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &forbidden };
        var source = input.source();
        source.max_read_size = 1;

        var storage: Storage(2048 + 2) = .{ .history = @splat(canary), .staging = @splat(canary) };
        var workspace = storage.workspace(Z);
        workspace.history = storage.history[1..][0..2048];
        workspace.staging = storage.staging[1..][0 .. decoded_len + 16];
        workspace.literal_page = workspace.literal_page[0..raw.page_len];
        var output: [decoded_len + 2]u8 = @splat(canary);
        var target: TrackingSink = .{ .bytes = output[1..][0..decoded_len] };
        const sink = target.sink();
        var decoder: Z.SourceSinkDecoder = undefined;
        try decoder.init(source, workspace, .{ .decode = .{ .max_block_size = lane.block_max } });
        const before = decoder.snapshot();
        const checkpoint = decoder.checkpoint();

        try t.expectError(lane.expected, decoder.pumpNextBlock(sink));
        const reads = input.calls;
        try t.expectError(lane.expected, decoder.pumpNextBlock(sink));
        try t.expectEqual(reads, input.calls);
        try t.expect(!input.forbidden_read);
        try t.expectEqualDeep(before, decoder.snapshot());
        try t.expectEqualDeep(checkpoint, decoder.checkpoint());
        try t.expectEqual(@as(usize, 0), target.calls);
        try t.expect(std.mem.allEqual(u8, &output, canary));
        try t.expect(std.mem.allEqual(u8, &storage.history, canary));
        try t.expectEqualSlices(u8, first, workspace.staging[0..first.len]);
        try t.expectEqual(canary, storage.staging[0]);
        try t.expect(std.mem.allEqual(u8, storage.staging[1 + first.len ..], canary));
    }
}

fn linearHistoryLiteralRetry(comptime Z: type) !void {
    const block_max = 64;
    const raw = RawLiteralSequenceBlock;
    const seed = "head-0123456789wxyz";
    // Two sequences with 20 literals and a three-byte match at distance 24.
    // The first match reaches into the seed, the second into the new block.
    const sequences = "\x02\x54\x12\x04\x00\xd6\x06";
    const first = raw.first_literals ++ "wxy";
    const middle = first ++ raw.second_literals ++ "jwx";
    // The terminal block matches the middle block's final four bytes for 64.
    const terminal = "\x00\x01\x54\x00\x02\x27\x3d";
    const plain = seed ++ middle ++ "%jwx" ** (block_max / 4);
    const middle_end = seed.len + middle.len;
    const refill = 3 * raw.page_len;
    const tentative = first ++ raw.second_literals[0 .. refill - raw.first_literals.len];

    var fixture: common.Fixture = .{};
    common.appendDataHeader(&fixture, 0x24, null, plain.len);
    common.appendRawBlock(&fixture, seed, false);
    const middle_offset = fixture.len;
    const literals_start = raw.append(&fixture, raw.literals, sequences, false);
    const last = fixture.len;
    common.appendBlockHeader(&fixture, 2, terminal.len, true);
    fixture.appendSlice(terminal);
    const footer = fixture.len;
    common.appendChecksum(&fixture, plain);

    var storage: Storage(plain.len + 2) = .{ .history = @splat(canary), .staging = @splat(canary) };
    var workspace = storage.workspace(Z);
    workspace.history = storage.history[1..][0..plain.len];
    workspace.staging = storage.staging[1..][0..block_max];
    workspace.literal_page = workspace.literal_page[0..raw.page_len];
    const reservation = workspace.history[seed.len..][0..block_max];
    var output: [plain.len + 2]u8 = @splat(canary);
    var target: TrackingSink = .{ .bytes = output[1..][0..plain.len], .expected_lease = workspace.history[0..seed.len] };
    const sink = target.sink();
    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .forbidden = &.{span(middle_offset, fixture.len)} };
    var source = input.source();
    source.max_read_size = 1;
    const options: Z.SourceSinkDecoder.Options = .{ .decode = .{ .max_block_size = block_max }, .history_as_output = true };
    var decoder: Z.SourceSinkDecoder = undefined;
    try decoder.init(source, workspace, options);
    const checkpoint = decoder.checkpoint();
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = middle_offset,
        .frame_output_written = seed.len,
        .next_output_offset = seed.len,
        .block_output_written = seed.len,
        .block_count = 1,
        .last_block = false,
    } });
    try t.expect(!input.forbidden_read);
    try t.expectEqualSlices(u8, seed, target.bytes[0..seed.len]);

    // Fail two bytes into a page refill in the second literal run. The
    // successful first run and the resident part of the second are scratch.
    const fault_at = literals_start + refill + 2;
    input.forbidden = &.{ span(0, middle_offset), span(fault_at, fault_at + 1), span(last, fixture.len) };
    target.expected_lease = reservation[0..middle.len];
    target.lease_output_start = seed.len;
    const before = decoder.snapshot();
    const writes = target.calls;
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink));
    try t.expect(input.forbidden_read);
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expectEqual(writes, target.calls);
    try t.expectEqualSlices(u8, seed, workspace.history[0..seed.len]);
    try t.expectEqualSlices(u8, tentative, reservation[0..tentative.len]);
    try t.expect(std.mem.allEqual(u8, reservation[tentative.len..], canary));
    try t.expect(std.mem.allEqual(u8, output[1 + seed.len ..], canary));

    input.forbidden_read = false;
    input.forbidden = &.{ span(0, middle_offset), span(last, fixture.len) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = last,
        .frame_output_written = middle_end,
        .next_output_offset = middle_end,
        .block_output_written = middle.len,
        .block_count = 2,
        .last_block = false,
    } });
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expect(!input.forbidden_read);
    try t.expectEqualSlices(u8, plain[0..middle_end], target.bytes[0..middle_end]);
    try t.expect(std.mem.allEqual(u8, output[1 + middle_end ..], canary));

    target.expected_lease = workspace.history[middle_end..];
    target.lease_output_start = middle_end;
    input.forbidden = &.{ span(0, last), span(footer, fixture.len) };
    try expectEvent(Z, &decoder, sink, .{ .block = .{
        .frame_input_offset = 0,
        .next_input_offset = footer,
        .frame_output_written = plain.len,
        .next_output_offset = plain.len,
        .block_output_written = block_max,
        .block_count = 3,
        .last_block = true,
    } });
    try t.expectEqualDeep(checkpoint, decoder.checkpoint());
    try t.expect(!input.forbidden_read);
    const final_writes = target.calls;
    input.forbidden = &.{span(0, footer)};
    const complete: Z.SourceStreamCheckpoint = .{ .compressed_offset = fixture.len, .decoded_len = plain.len, .data_frames = 1 };
    try expectEvent(Z, &decoder, sink, .{ .element = resultAt(Z, options, complete) });
    try t.expectEqualDeep(complete, decoder.checkpoint());
    try t.expectEqual(@as(?Z.SourceSinkDecoder.BlockResult, null), try decoder.pumpNextBlock(sink));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(final_writes, target.calls);
    try t.expectEqualSlices(u8, plain, target.bytes);
    try t.expectEqualSlices(u8, plain, workspace.history);
    try t.expectEqual(canary, output[0]);
    try t.expectEqual(canary, output[output.len - 1]);
    try t.expectEqual(canary, storage.history[0]);
    try t.expectEqual(canary, storage.history[storage.history.len - 1]);
    try t.expect(std.mem.allEqual(u8, &storage.staging, canary));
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
    try wrappingHistoryLeases(Z);
    try wrappingLiteralAndLimitErrors(Z);
    try wrappedContiguousMatchRespectsWindow(Z);
    try stagedBlockCapWithOversizedWorkspace(Z);
    try linearHistoryLiteralRetry(Z);
    try checksumFailure(Z);
    try ignoredChecksumRetry(Z);
    try verifiedModeRejection(Z);
    try legacyBlock(Z);
}
