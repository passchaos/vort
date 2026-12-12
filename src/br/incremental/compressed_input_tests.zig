const std = @import("std");
const core = @import("../../core.zig");
const SliceSource = @import("../../io/source.zig").SliceSource;
const BufferSink = @import("../../io/sink.zig").BufferSink;
const t = std.testing;
const Count = core.StreamCount;

// Brotli quality 5 on a repeated four-byte pattern. A final Huffman
// lookup can accept one byte beyond this stream when it is offered.
const wire = "\x1b\xfa\x00\x00\x8c\xd4\x48\x4d\x73\xbb\xd6\xf1\x4a\x8c\x17\x00\x31\x5a\x00\xb1\x64";
const plain = ("\x89\x5e\x3a\xf1" ** 63)[0..251];
const suffix = "\x06"; // Independent stream with no output.
const joined = wire ++ suffix;
// WBITS=16 and a final insert-only compressed meta-block for "hello".
const final_hello = "\x82\x00\x00\x00\x34\x5a\x19\xdb\x9b\x40\x21\x00\xa9\x01";

pub fn contracts(comptime B: type) !void {
    const Decoder = B.IncrementalCopyStreamDecoder;
    inline for (.{ false, true }) |borrowed| {
        try prefixAndNextFrame(Decoder, borrowed);
        try acceptedLookahead(Decoder, borrowed);
        try failures(Decoder, borrowed);
    }
    try metaBlockPause(Decoder);
    try widePledge(Decoder);
    try sourceNextStream(B.CopySourceDecoder);
}

fn stepOutput(comptime borrowed: bool, decoder: anytype, input: []const u8, output: []u8) @TypeOf(decoder.*).Error!core.StepResult {
    if (!borrowed) return decoder.step(input, output);
    const step = try decoder.stepBorrowed(input, output.len);
    @memcpy(output[0..step.output.len], step.output);
    return .{ .status = step.status, .progress = step.progress };
}

noinline fn prefixAndNextFrame(comptime Decoder: type, comptime borrowed: bool) !void {
    var history: [plain.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    for ([_]bool{ false, true }) |exact| {
        const prefix: Decoder.Options = .{ .allow_trailing_data = true, .expected_output_len = plain.len };
        var decoder = if (exact)
            Decoder.initExactCompressedSize(&history, prefix, wire.len)
        else
            Decoder.initWithOptions(&history, .{
                .allow_trailing_data = true,
                .expected_output_len = plain.len,
                .max_compressed_len = wire.len,
            });

        var read: usize = 0;
        var written: usize = 0;
        for (0..joined.len + plain.len + 1) |_| {
            const step = try stepOutput(borrowed, &decoder, joined[read..], output[written..][0..@min(1, output.len - written)]);
            read += step.progress.input_read;
            written += step.progress.output_written;
            try t.expect(read <= wire.len);
            if (step.status == .done) break;
            try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        }
        try decoder.finish();
        try t.expectEqual(wire.len, read);
        try t.expectEqual(plain.len, written);
        try t.expectEqualSlices(u8, plain, &output);
        try t.expectEqual(@as(Count, wire.len), decoder.snapshot().total_compressed);
        try t.expectEqualStrings("", decoder.trailingInput());

        try decoder.nextFrameExactCompressedSize(.{ .expected_output_len = 0 }, suffix.len);
        try t.expectEqual(@as(?Count, suffix.len), decoder.snapshot().expected_compressed_len);
        try t.expectEqual(@as(Count, 0), decoder.snapshot().input_read);
        const next = try stepOutput(borrowed, &decoder, joined[read..], &.{});
        try t.expectEqual(.done, next.status);
        try t.expectEqual(suffix.len, next.progress.input_read);
        try t.expectEqual(@as(Count, joined.len), decoder.snapshot().total_compressed);
        try t.expectEqual(@as(Count, 2), decoder.snapshot().frame_count);
    }
}

noinline fn acceptedLookahead(comptime Decoder: type, comptime borrowed: bool) !void {
    var history: [plain.len]u8 = undefined;
    var decoder = Decoder.initExactCompressedSize(&history, .{ .allow_trailing_data = true }, joined.len);
    var read: usize = 0;
    var byte: [1]u8 = undefined;
    for (0..joined.len + plain.len + 1) |_| {
        const step = stepOutput(borrowed, &decoder, joined[read..], &byte) catch |err| {
            try t.expectEqual(error.SizeMismatch, err);
            const state = decoder.snapshot();
            try t.expectEqual(@as(Count, joined.len), state.input_read);
            try t.expectEqual(@as(Count, wire.len), state.total_compressed);
            try t.expectEqual(@as(Count, plain.len), state.output_written);
            try t.expectEqual(@as(Count, 0), state.frame_count);
            try t.expectEqualStrings(suffix, decoder.trailingInput());
            try t.expectEqualSlices(u8, plain, &history);
            try expectSticky(&decoder, error.SizeMismatch);
            return;
        };
        try t.expect(step.status != .done and (step.progress.input_read != 0 or step.progress.output_written != 0));
        read += step.progress.input_read;
    }
    return error.TestUnexpectedResult;
}

fn expectSticky(decoder: anytype, expected: anyerror) !void {
    try t.expectEqualStrings(@errorName(expected), decoder.snapshot().last_error_name);
    try t.expectError(expected, decoder.finish());
    try t.expectError(expected, decoder.stepBorrowed("", 0));
    try t.expectError(expected, decoder.nextFrameExactCompressedSize(.{}, 1));
}

noinline fn failures(comptime Decoder: type, comptime borrowed: bool) !void {
    const Case = struct {
        options: Decoder.Options,
        offered: []const u8 = joined,
        expected: Decoder.Error,
        accepted: usize = 0,
        phase: Decoder.Phase = .window,
    };
    const cases = [_]Case{
        .{ .options = .{ .expected_compressed_len = wire.len }, .expected = error.SizeMismatch },
        .{ .options = .{ .max_compressed_len = wire.len }, .expected = error.OutputLimitExceeded },
        .{ .options = .{ .allow_trailing_data = true, .expected_compressed_len = 0 }, .expected = error.TruncatedFrame },
        .{
            .options = .{ .allow_trailing_data = true, .expected_compressed_len = 1, .decode = .{ .allow_large_window = true } },
            .offered = "\x11\x59",
            .expected = error.TruncatedFrame,
            .accepted = 1,
        },
        .{
            .options = .{ .allow_trailing_data = true, .expected_compressed_len = 4 },
            .expected = error.TruncatedFrame,
            .accepted = 4,
            .phase = .compressed_header,
        },
        .{
            .options = .{ .allow_trailing_data = true, .max_compressed_len = 4 },
            .expected = error.OutputLimitExceeded,
            .accepted = 4,
            .phase = .compressed_header,
        },
    };
    const canary = 0xa5;
    var history: [plain.len]u8 = undefined;
    var out: [plain.len]u8 = undefined;
    var decoder = Decoder.init(&history);
    for (cases) |case| {
        decoder.resetWithOptions(case.options);
        @memset(&history, canary);
        @memset(&out, canary);
        try t.expectError(case.expected, stepOutput(borrowed, &decoder, case.offered, &out));
        const state = decoder.snapshot();
        try t.expectEqual(case.phase, state.phase);
        try t.expectEqual(@as(Count, case.accepted), state.input_read);
        try t.expectEqual(@as(?Count, case.accepted), state.error_input_offset);
        try t.expectEqual(core.Progress{ .input_read = case.accepted }, state.last_step_progress);
        try t.expect(std.mem.allEqual(u8, &history, canary));
        try t.expect(std.mem.allEqual(u8, &out, canary));
        if (case.expected == error.OutputLimitExceeded)
            try t.expectEqualStrings("raise_compressed_limit", decoder.diagnostics().recoverability_hint_name);
        try expectSticky(&decoder, case.expected);
    }

    decoder.resetWithOptions(.{ .expected_compressed_len = wire.len });
    const partial = try stepOutput(borrowed, &decoder, wire[0..4], &out);
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(@as(usize, 4), partial.progress.input_read);
    try t.expectError(error.SizeMismatch, decoder.finish());
    try t.expectEqual(@as(?Count, 4), decoder.diagnostics().error_input_offset);
    try t.expectError(error.SizeMismatch, stepOutput(borrowed, &decoder, wire[4..], &out));
}

noinline fn metaBlockPause(comptime Decoder: type) !void {
    const input = final_hello ++ suffix;
    var history: [5]u8 = undefined;
    var decoder = Decoder.initExactCompressedSize(&history, .{ .allow_trailing_data = true }, final_hello.len);
    const boundary = try decoder.stepBorrowedToMetaBlock(input, history.len);
    try t.expect(boundary.block_boundary);
    try t.expectEqualStrings("hello", boundary.output);
    try t.expectEqual(final_hello.len, boundary.progress.input_read);
    try t.expect(decoder.metaBlockBoundary().?.final);
    try t.expectEqual(@as(Count, 0), decoder.snapshot().frame_count);
    try decoder.finish();
    const done = try decoder.stepBorrowedToMetaBlock(input[boundary.progress.input_read..], 0);
    try t.expectEqual(.done, done.status);
    try t.expectEqual(core.Progress{}, done.progress);
    try t.expectEqualStrings("", decoder.trailingInput());
    try t.expectEqual(@as(Count, final_hello.len), decoder.snapshot().total_compressed);
    try decoder.finish();
}

noinline fn widePledge(comptime Decoder: type) !void {
    const pledge: Count = (@as(Count, 1) << 32) + 17;
    var decoder = Decoder.initExactCompressedSize(&.{}, .{
        .allow_trailing_data = true,
        .max_compressed_len = pledge + 3,
    }, pledge);
    // Model the final empty header after a long byte-aligned stored prefix.
    decoder.phase = .trailer;
    decoder.total_input = pledge - 1;
    try t.expectEqual(@as(?Count, pledge), decoder.snapshot().expected_compressed_len);
    const done = try decoder.step("\x03" ++ suffix, &.{});
    try t.expectEqual(.done, done.status);
    try t.expectEqual(core.Progress{ .input_read = 1 }, done.progress);
    try t.expectEqual(pledge, decoder.snapshot().total_compressed);
    try decoder.finish();
}

noinline fn sourceNextStream(comptime Decoder: type) !void {
    const early_eof = final_hello[0..4];
    const input_base = 4;
    const output_base = 3;
    const data = final_hello ++ suffix ++ early_eof;
    var input = SliceSource{ .bytes = "skip" ++ data };
    var output = BufferSink.init(t.allocator);
    defer output.deinit();
    var history: [5]u8 = undefined;
    var scratch: [data.len]u8 = undefined;
    var decoder = try Decoder.init(.{
        .input_offset = input_base,
        .input_len = data.len,
        .output_offset = output_base,
        .decode = .{ .allow_trailing_data = true, .expected_compressed_len = final_hello.len },
    }, &history, &scratch);
    defer decoder.deinit();
    const source = input.source();
    const sink = output.sink();

    const boundary = try decoder.pumpNextMetaBlock(source, sink);
    try t.expect(boundary == .meta_block);
    try t.expect(boundary.meta_block.final);
    try t.expectEqualStrings("hello", output.bytes.items[output_base..]);
    const first = try decoder.pump(source, sink);
    try t.expectEqual(@as(u64, input_base + final_hello.len), first.next_input_offset);
    try t.expectEqual(@as(u64, output_base + 5), first.next_output_offset);
    try t.expectEqual(suffix.len + early_eof.len, decoder.snapshot().buffered_input);

    try decoder.nextStream(.{
        .allow_trailing_data = true,
        .expected_compressed_len = suffix.len,
        .max_compressed_len = suffix.len,
    });
    try t.expectEqual(@as(?Count, suffix.len), decoder.decodeSnapshot().expected_compressed_len);
    const second = try decoder.pump(source, sink);
    try t.expectEqual(first.next_input_offset + suffix.len, second.next_input_offset);
    try t.expectEqual(first.next_output_offset, second.next_output_offset);
    try t.expectEqual(@as(Count, final_hello.len + suffix.len), decoder.decodeSnapshot().total_compressed);

    try decoder.nextStream(.{ .expected_compressed_len = final_hello.len });
    try t.expectError(error.SizeMismatch, decoder.pump(source, sink));
    try t.expectEqual(@as(Count, early_eof.len), decoder.decodeSnapshot().input_read);
    try t.expectError(error.SizeMismatch, decoder.pump(source, sink));
    try t.expectEqualStrings("hello", output.bytes.items[output_base..]);
}
