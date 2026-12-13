//! End-to-end checks for buffered input with independent output staging.
const std = @import("std");
const BufferSink = @import("../../io/sink.zig").BufferSink;
const common = @import("huffman_literal_tests/common.zig");
const fixtures = @import("stream_cursor_tests/common.zig");
const min_page = @import("literal_stream.zig").minimum_page_len;
const t = std.testing;

pub fn contracts(comptime Z: type) !void {
    const window = 1024;
    const first = "-" ** 1010 ++ "abcdefgh";
    const second = "IJKLMNOP";
    const seed = "abcdefghIJKLMNOP";
    const third = seed ++ seed[0..9];
    const next_seed = third[third.len - 16 ..];
    const fourth = next_seed ++ next_seed[0..9];
    const expected = first ++ second ++ third ++ fourth;

    // No literals and one sequence with predefined LL/OF/ML tables. Their
    // initial states are 0, 19, 11, with 4 offset bits holding 3. The match
    // copies 25 bytes at distance 16 and therefore overlaps current output.
    const payload = "\x00\x01\x00\xb3\x4c\x20";
    var fixture: fixtures.Fixture = .{};
    fixtures.appendDataHeader(&fixture, 0x04, 0, null);
    fixtures.appendRawBlock(&fixture, first, false);
    fixtures.appendRawBlock(&fixture, second, false);
    fixtures.appendBlockHeader(&fixture, 2, payload.len, false);
    fixture.appendSlice(payload);
    const first_match_marker = fixture.len - 1;
    fixtures.appendBlockHeader(&fixture, 2, payload.len, true);
    fixture.appendSlice(payload);
    const frame_payload_end = fixture.len;
    fixtures.appendChecksum(&fixture, expected);

    const oracle = try Z.decodeFrameAlloc(t.allocator, fixture.bytes());
    defer t.allocator.free(oracle);
    try t.expectEqualSlices(u8, expected, oracle);

    var input: common.TrackingSource = .{ .bytes = fixture.bytes(), .max_chunk = 3 };
    var source = input.source();
    source.max_read_size = 5;
    var buffered: common.byte_source.BlockReadSource = .{ .input = source };
    var sink = BufferSink.init(t.allocator);
    defer sink.deinit();
    var decoder: Z.SourceSinkDecoder = undefined;
    var history: [window + 2]u8 = @splat(0xa5);
    var staging: [window + 2]u8 = @splat(0xa5);
    var literal: [min_page + 2]u8 = @splat(0xa5);
    var sequence: [min_page + payload.len + 2]u8 = @splat(0xa5);
    var workspace: Z.SourceFrameWorkspace = .{
        .history = history[1 .. history.len - 1],
        .staging = staging[1 .. staging.len - 1],
        .literal_page = literal[1 .. literal.len - 1],
        .sequence_page = sequence[1 .. sequence.len - 1],
    };
    try decoder.init(buffered.source(), workspace, .{});
    _ = try decoder.pumpNextBlock(sink.sink());
    _ = try decoder.pumpNextBlock(sink.sink());
    const checkpoint = decoder.snapshot();
    const history_before = history;
    input.fault_span = .{ .offset = first_match_marker, .len = 1 };
    input.mode = .fail;
    try t.expectError(error.SourceReadFailed, decoder.pumpNextBlock(sink.sink()));
    try t.expectEqual(checkpoint, decoder.snapshot());
    try t.expectEqualSlices(u8, &history_before, &history);
    try t.expectEqualSlices(u8, first ++ second, sink.bytes.items);

    input.reset();
    _ = try decoder.pump(sink.sink());
    try t.expectEqualSlices(u8, expected, sink.bytes.items);
    // A paged replay would have filled this prefix with sequence data.
    try t.expect(std.mem.allEqual(u8, sequence[1..][0..min_page], 0xa5));

    input.reset();
    sink.bytes.clearRetainingCapacity();
    try decoder.init(buffered.source(), workspace, .{});
    const result = try decoder.pump(sink.sink());
    try t.expectEqual(@as(u64, fixture.len), result.input_read);
    try t.expectEqual(fixture.len, input.bytes_returned);

    input.reset();
    sink.bytes.clearRetainingCapacity();
    const full_page = workspace.sequence_page;
    workspace.sequence_page = full_page[0 .. full_page.len - 1];
    try decoder.init(buffered.source(), workspace, .{});
    _ = try decoder.pump(sink.sink());
    try t.expectEqualSlices(u8, expected, sink.bytes.items);
    try t.expect(input.bytes_returned > fixture.len);

    input.reset();
    sink.bytes.clearRetainingCapacity();
    workspace.sequence_page = full_page;
    fixture.storage[frame_payload_end - 1] = 0;
    try decoder.init(buffered.source(), workspace, .{});
    try t.expectError(error.CorruptFrame, decoder.pump(sink.sink()));
    try t.expectEqualSlices(u8, first ++ second ++ third, sink.bytes.items);
    try t.expectEqual(frame_payload_end, input.bytes_returned);
    for ([_][]const u8{ &history, &staging, &literal, &sequence }) |guarded| {
        try t.expectEqual(@as(u8, 0xa5), guarded[0]);
        try t.expectEqual(@as(u8, 0xa5), guarded[guarded.len - 1]);
    }
}
