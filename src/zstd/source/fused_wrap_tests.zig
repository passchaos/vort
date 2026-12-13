//! Source-to-sink contracts for the separately admitted resident block path.
const std = @import("std");
const byte_sink = @import("../../io/sink.zig");
const common = @import("huffman_literal_tests/common.zig");
const wire_fixtures = @import("stream_cursor_tests/common.zig");
const t = std.testing;

fn forceWrapping(original: []const u8) ![]u8 {
    // This checksummed fixture has a two-byte pledged size and a separate
    // Window_Descriptor. Remove the pledge while keeping its original window.
    if (original.len < 8 or original[4] != 0x44) return error.TestUnexpectedResult;
    const result = try t.allocator.alloc(u8, original.len - 2);
    @memcpy(result[0..6], original[0..6]);
    result[4] = 0x04;
    @memcpy(result[6..], original[8..]);
    return result;
}

const Output = struct {
    bytes: []u8,
    written: usize = 0,
    stop: ?usize = null,

    fn sink(self: *Output) byte_sink.Sink {
        return .{ .context = self, .write_at = write, .set_len = unexpectedFinish, .max_write_size = 7 };
    }

    fn unexpectedFinish(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }

    fn write(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        const stop = self.stop orelse self.bytes.len;
        if (offset != self.written or self.written >= stop) return error.SinkWriteFailed;
        const amount = @min(stop - self.written, bytes.len);
        @memcpy(self.bytes[self.written..][0..amount], bytes[0..amount]);
        self.written += amount;
        return amount;
    }
};

fn toSpan(range: common.source_input.Range) common.Span {
    return .{ .offset = @intCast(range.offset), .len = @intCast(range.len) };
}

pub const HistoryMode = enum { wrapping, linear };

pub fn rawContracts(comptime Z: type) !void {
    const original = try common.decodeHex(wire_fixtures.all_fse_raw_hex);
    defer t.allocator.free(original);
    const expected = try Z.decodeFrameAlloc(t.allocator, original);
    defer t.allocator.free(expected);
    var original_input: common.TrackingSource = .{ .bytes = original };
    const original_frame = try common.source_frame.parseDataFrameHeader(try common.availableRange(&original_input), .standard);
    try t.expect(!original_frame.header.has_checksum);
    try t.expect(original_frame.header.window_size <= 128 * 1024);
    var unpledged: wire_fixtures.Fixture = .{};
    wire_fixtures.appendDataHeader(&unpledged, 0, 0x38, null);
    unpledged.appendSlice(original[@intCast(original_frame.first_block_offset)..]);

    for ([_]HistoryMode{ .linear, .wrapping }) |mode| {
        const wire = if (mode == .linear) original else unpledged.bytes();
        var input: common.TrackingSource = .{ .bytes = wire, .max_chunk = 7 };
        const frame = try common.source_frame.parseDataFrameHeader(try common.availableRange(&input), .standard);
        if (mode == .linear) try t.expectEqual(@as(?u64, @intCast(expected.len)), frame.header.content_size);
        const block = try common.source_frame.parseFirstBlock(frame);
        try t.expect(block.header.last);
        const layout = try common.source_literals.finishLayout(try common.source_literals.parsePrefix(block.payload, false));
        try t.expect(layout.kind == .raw and layout.sequence_count != 0);
        const forbidden = [_]common.Span{ toSpan(layout.literal_payload), toSpan(layout.sequence_payload) };

        const window: usize = @intCast(frame.header.window_size);
        const block_max = frame.header.block_size_max;
        const history_len = window + if (mode == .wrapping) 2 * block_max else 0;
        const history = try t.allocator.alloc(u8, history_len + 2);
        defer t.allocator.free(history);
        const staging = try t.allocator.alloc(u8, block_max);
        defer t.allocator.free(staging);
        const output = try t.allocator.alloc(u8, expected.len);
        defer t.allocator.free(output);
        var literal: [9]u8 = @splat(0xa5);
        var sequence: [9]u8 = undefined;
        @memset(history, 0xa5);
        @memset(staging, 0xa5);
        try t.expect(layout.regenerated_size > literal.len);
        const workspace: Z.SourceFrameWorkspace = .{
            .history = history[1..][0..history_len],
            .staging = staging,
            .literal_page = &literal,
            .sequence_page = &sequence,
        };
        var decoder: Z.SourceSinkDecoder = undefined;
        var sink: Output = .{ .bytes = output, .stop = 7 };
        input.reset();
        input.forbidden = &forbidden;
        try decoder.init(input.source(), workspace, .{ .history_as_output = true });
        try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink.sink()));
        try t.expect(input.forbidden_read and sink.written == 0);

        input.reset();
        var resident: common.byte_source.ResidentSource = .{ .input = input.source(), .bytes = wire };
        try decoder.init(resident.source(), workspace, .{ .history_as_output = true });
        try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(sink.sink()));
        try t.expectEqual(@as(usize, 7), sink.written);
        try t.expectEqualSlices(u8, expected[0..7], output[0..7]);
        sink.stop = null;
        const result = try decoder.pump(sink.sink());
        try t.expectEqual(@as(u64, @intCast(wire.len)), result.input_read);
        try t.expectEqualSlices(u8, expected, output);
        try t.expect(!input.forbidden_read);
        try t.expect(std.mem.allEqual(u8, &literal, 0xa5));
        try t.expect(std.mem.allEqual(u8, staging, 0xa5));
        try t.expectEqual(@as(u8, 0xa5), history[0]);
        try t.expectEqual(@as(u8, 0xa5), history[history.len - 1]);
    }
}

pub fn contracts(comptime Z: type, mode: HistoryMode) !void {
    const original = try common.decodeHex(common.repeat_hex);
    defer t.allocator.free(original);
    const unpledged = if (mode == .wrapping) try forceWrapping(original) else null;
    defer if (unpledged) |wire| t.allocator.free(wire);
    const wire = unpledged orelse original;
    const expected = try Z.decodeFrameAlloc(t.allocator, original);
    defer t.allocator.free(expected);
    var input: common.TrackingSource = .{ .bytes = wire, .max_chunk = 7 };
    const frame = try common.source_frame.parseDataFrameHeader(try common.availableRange(&input), .standard);
    const block = try common.source_frame.parseFirstBlock(frame);
    const layout = try common.source_literals.finishLayout(try common.source_literals.parsePrefix(block.payload, false));
    const streams = try common.streamRanges(layout);
    const forbidden = [_]common.Span{ toSpan(streams[0]), toSpan(streams[1]), toSpan(streams[2]), toSpan(streams[3]) };
    const window: usize = @intCast(frame.header.window_size);
    if (mode == .linear) {
        try t.expectEqual(@as(?u64, @intCast(expected.len)), frame.header.content_size);
        try t.expect(expected.len <= window);
    }
    const history = try t.allocator.alloc(u8, window + if (mode == .wrapping) 2 * frame.header.block_size_max else 0);
    defer t.allocator.free(history);
    const staging = try t.allocator.alloc(u8, frame.header.block_size_max);
    defer t.allocator.free(staging);
    const literal = try t.allocator.alloc(u8, layout.regenerated_size + 2);
    defer t.allocator.free(literal);
    const bytes = try t.allocator.alloc(u8, expected.len + 2);
    defer t.allocator.free(bytes);
    var sequence: [9]u8 = undefined;
    var workspace: Z.SourceFrameWorkspace = .{
        .history = history,
        .staging = staging,
        .literal_page = literal[1 .. literal.len - 1],
        .sequence_page = &sequence,
    };

    var decoder: Z.SourceSinkDecoder = undefined;
    var callback = input.source();
    callback.max_read_size = 7;
    var resident: common.byte_source.ResidentSource = .{ .input = callback, .bytes = wire };
    const view = resident.source();
    var output: Output = .{ .bytes = bytes[1 .. bytes.len - 1], .stop = 7 };
    @memset(bytes, 0xa5);
    @memset(literal, 0xa5);
    input.reset();
    input.forbidden = &forbidden;
    input.mode = .fail;
    input.fault_call = 1;
    try decoder.init(view, workspace, .{ .history_as_output = true });
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(output.sink()));
    try t.expectEqual(@as(usize, 0), output.written);
    input.reset();
    try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(output.sink()));
    try t.expect(!input.forbidden_read);
    try t.expectEqual(@as(usize, 7), output.written);
    try t.expectEqualSlices(u8, expected[0..7], output.bytes[0..7]);
    try t.expectEqualSlices(u8, expected[0..7], workspace.history[0..7]);
    const reads_after_block = input.calls;
    output.stop = null;
    const first = (try decoder.pumpNextBlock(output.sink())) orelse return error.TestUnexpectedResult;
    try t.expect(first == .block);
    try t.expectEqual(reads_after_block, input.calls);
    input.forbidden = &.{};
    const result = try decoder.pump(output.sink());
    try t.expectEqual(@as(u64, @intCast(wire.len)), result.input_read);
    try t.expectEqualSlices(u8, expected, output.bytes);
    try t.expectEqual(@as(u8, 0xa5), bytes[0]);
    try t.expectEqual(@as(u8, 0xa5), bytes[bytes.len - 1]);
    try t.expectEqual(@as(u8, 0xa5), literal[0]);
    try t.expectEqual(@as(u8, 0xa5), literal[literal.len - 1]);

    // A literal page one byte short leaves the block using its idle
    // staging buffer. No literal callback or literal-page write is needed.
    input.reset();
    input.forbidden = &forbidden;
    output.written = 0;
    workspace.literal_page = workspace.literal_page[0 .. workspace.literal_page.len - 1];
    @memset(literal, 0xa5);
    try decoder.init(view, workspace, .{ .history_as_output = true });
    const borrowed = (try decoder.pumpNextBlock(output.sink())) orelse return error.TestUnexpectedResult;
    try t.expect(borrowed == .block);
    try t.expect(!input.forbidden_read);
    try t.expect(std.mem.allEqual(u8, literal, 0xa5));
    input.forbidden = &.{};
    _ = try decoder.pump(output.sink());
    try t.expectEqualSlices(u8, expected, output.bytes);

    // A late Huffman marker failure must not override the earlier sequence
    // read failure in the paged executor, or publish partial plaintext.
    const broken = try t.allocator.dupe(u8, wire);
    defer t.allocator.free(broken);
    broken[@intCast(streams[3].offset + streams[3].len - 1)] = 0;
    const sequence_last = layout.sequence_payload.offset + layout.sequence_payload.len - 1;
    workspace.literal_page = literal[1 .. literal.len - 1];
    input = .{
        .bytes = broken,
        .fault_span = .{ .offset = @intCast(sequence_last), .len = 1 },
        .mode = .fail,
    };
    resident.bytes = broken;
    output.written = 0;
    @memset(bytes, 0xa5);
    try decoder.init(view, workspace, .{ .history_as_output = true });
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(output.sink()));
    try t.expectEqual(@as(usize, 0), output.written);
    input.mode = .normal;
    try t.expectError(error.CorruptFrame, decoder.pumpNextBlock(output.sink()));
    try t.expectEqual(@as(usize, 0), output.written);
    try t.expect(std.mem.allEqual(u8, bytes, 0xa5));
}

pub fn lateFailure(comptime Z: type) !void {
    const original = try common.decodeHex(common.repeat_hex);
    defer t.allocator.free(original);
    const unpledged = try forceWrapping(original);
    defer t.allocator.free(unpledged);
    const prefix = "already acknowledged raw block";
    const wire = try t.allocator.alloc(u8, unpledged.len + 3 + prefix.len);
    defer t.allocator.free(wire);
    const first_header = 6;
    const first_compressed = first_header + 3 + prefix.len;
    @memcpy(wire[0..first_header], unpledged[0..first_header]);
    std.mem.writeInt(u24, wire[first_header..][0..3], prefix.len << 3, .little);
    @memcpy(wire[first_header + 3 .. first_compressed], prefix);
    @memcpy(wire[first_compressed..], unpledged[first_header..]);

    var input: common.TrackingSource = .{ .bytes = wire };
    const frame = try common.source_frame.parseDataFrameHeader(try common.availableRange(&input), .standard);
    const block = try common.blockAt(&input, 1);
    const layout = try common.source_literals.finishLayout(try common.source_literals.parsePrefix(block.payload, false));
    const block_max = frame.header.block_size_max;
    const history = try t.allocator.alloc(u8, @as(usize, @intCast(frame.header.window_size)) + 2 * block_max);
    defer t.allocator.free(history);
    const staging = try t.allocator.alloc(u8, block_max);
    defer t.allocator.free(staging);
    const literal = try t.allocator.alloc(u8, layout.regenerated_size);
    defer t.allocator.free(literal);
    const bytes = try t.allocator.alloc(u8, 2 * block_max);
    defer t.allocator.free(bytes);
    var sequence: [9]u8 = undefined;
    const workspace: Z.SourceFrameWorkspace = .{
        .history = history,
        .staging = staging,
        .literal_page = literal,
        .sequence_page = &sequence,
    };

    var decoder: Z.SourceSinkDecoder = undefined;
    var output: Output = .{ .bytes = bytes };
    try decoder.init(input.source(), workspace, .{ .history_as_output = true });
    _ = try decoder.pumpNextBlock(output.sink());
    try t.expectEqual(prefix.len, output.written);
    _ = try decoder.pumpNextBlock(output.sink());
    const output_limit = output.written - 1;
    try t.expect(output_limit > prefix.len + 16);

    // Admit several sequences, then fail the trial on the one-byte-short
    // output cap. The ordinary path faults at its first sequence refill.
    @memset(history, 0xa5);
    @memset(bytes, 0xa5);
    input.reset();
    output.written = 0;
    var resident: common.byte_source.ResidentSource = .{ .input = input.source(), .bytes = wire };
    try decoder.init(resident.source(), workspace, .{
        .history_as_output = true,
        .decode = .{ .frame_decoded_max = output_limit },
    });
    _ = try decoder.pumpNextBlock(output.sink());
    const forbidden = [_]common.Span{.{
        .offset = @intCast(layout.sequence_payload.offset + layout.sequence_payload.len - 1),
        .len = 1,
    }};
    input.forbidden = &forbidden;
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(output.sink()));
    try t.expect(input.forbidden_read);
    try t.expect(!std.mem.allEqual(u8, history[prefix.len..output_limit], 0xa5));
    try t.expect(std.mem.allEqual(u8, history[output_limit..], 0xa5));
    try t.expectEqualSlices(u8, prefix, history[0..prefix.len]);
    try t.expectEqual(prefix.len, output.written);
    try t.expectEqualSlices(u8, prefix, bytes[0..prefix.len]);
    try t.expect(std.mem.allEqual(u8, bytes[prefix.len..], 0xa5));

    input.forbidden = &.{};
    try t.expectError(error.OutputLimitExceeded, decoder.pumpNextBlock(output.sink()));
    try t.expectEqual(prefix.len, output.written);
    try t.expectEqualSlices(u8, prefix, history[0..prefix.len]);
    try t.expect(std.mem.allEqual(u8, history[output_limit..], 0xa5));
}

pub fn bufferedContracts(comptime Z: type) !void {
    const wire = try common.decodeHex(wire_fixtures.all_fse_raw_hex);
    defer t.allocator.free(wire);
    const expected = try Z.decodeFrameAlloc(t.allocator, wire);
    defer t.allocator.free(expected);
    const base = 0x1234_5678_9000;
    var input: common.TrackingSource = .{ .bytes = wire, .base_offset = base, .max_chunk = 3 };
    const frame = try common.source_frame.parseDataFrameHeader(try common.availableRange(&input), .standard);
    const block = try common.source_frame.parseFirstBlock(frame);
    try t.expect(block.header.last and !frame.header.has_checksum);
    const block_end: usize = @intCast(block.payload.offset - base + block.payload.len);
    const min_page = @import("literal_stream.zig").minimum_page_len;
    var sequence: [min_page + 2]u8 = @splat(0xa5);
    const staging = try t.allocator.alloc(u8, frame.header.block_size_max + 2);
    defer t.allocator.free(staging);
    const window: usize = @intCast(frame.header.window_size);
    const history = try t.allocator.alloc(u8, window + 2);
    defer t.allocator.free(history);
    const guarded = try t.allocator.alloc(u8, expected.len + 2);
    defer t.allocator.free(guarded);
    var literal: [min_page]u8 = undefined;
    @memset(staging, 0xa5);
    @memset(history, 0xa5);
    @memset(guarded, 0xa5);
    const workspace: Z.SourceFrameWorkspace = .{
        .history = history[1..][0..window],
        .staging = staging[1..][0..frame.header.block_size_max],
        .literal_page = &literal,
        .sequence_page = sequence[1..][0 .. sequence.len - 2],
    };
    var source = input.source();
    source.max_read_size = 7;
    var buffered: common.byte_source.BlockReadSource = .{ .input = source };

    for ([_]bool{ false, true }) |history_as_output| {
        var decoder: Z.SourceSinkDecoder = undefined;
        var output: Output = .{ .bytes = guarded[1..][0..expected.len], .stop = 7 };
        input.reset();
        input.fault_span = .{ .offset = block_end - 1, .len = 1 };
        input.mode = .fail;
        try decoder.init(buffered.source(), workspace, .{
            .input_offset = base,
            .history_as_output = history_as_output,
        });
        try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(output.sink()));
        const checkpoint = decoder.snapshot();
        try t.expectEqual(@as(usize, 0), output.written);
        try t.expectEqual(@as(u64, 0), checkpoint.output_written);
        input.mode = .zero;
        try t.expectError(error.TruncatedFrame, decoder.pumpNextBlock(output.sink()));
        try t.expectEqual(checkpoint, decoder.snapshot());
        input.mode = .normal;
        try t.expectError(error.SinkWriteFailed, decoder.pumpNextBlock(output.sink()));
        try t.expectEqualSlices(u8, expected[0..7], output.bytes[0..7]);
        const calls = input.calls;
        output.stop = null;
        _ = try decoder.pumpNextBlock(output.sink());
        try t.expectEqual(calls, input.calls);
        const result = try decoder.pump(output.sink());
        try t.expectEqual(@as(u64, wire.len), result.input_read);
        try t.expectEqualSlices(u8, expected, output.bytes);
    }

    // The staged route retains the original reads even when the source
    // permits bulk payload requests.
    var decoder: Z.SourceSinkDecoder = undefined;
    input.reset();
    var output: Output = .{ .bytes = guarded[1..][0..expected.len] };
    try decoder.init(buffered.source(), workspace, .{ .input_offset = base });
    _ = try decoder.pump(output.sink());
    try t.expectEqualSlices(u8, expected, output.bytes);
    const unbuffered_calls = input.calls;
    input.reset();
    output.written = 0;
    try decoder.init(source, workspace, .{ .input_offset = base });
    _ = try decoder.pump(output.sink());
    try t.expectEqual(unbuffered_calls, input.calls);

    // The buffered trial and its fallback must share bytes. The malformed
    // sequence terminator returns the ordinary decode error after one read
    // of the complete payload.
    wire[block_end - 1] = 0;
    input.reset();
    output.written = 0;
    try decoder.init(buffered.source(), workspace, .{ .input_offset = base, .history_as_output = true });
    try t.expectError(error.CorruptFrame, decoder.pump(output.sink()));
    try t.expectEqual(@as(usize, 0), output.written);
    try t.expectEqual(block_end, input.bytes_returned);
    for ([_][]const u8{ guarded, &sequence, staging, history }) |bytes| {
        try t.expectEqual(@as(u8, 0xa5), bytes[0]);
        try t.expectEqual(@as(u8, 0xa5), bytes[bytes.len - 1]);
    }
}
