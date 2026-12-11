//! Compare incremental Deflate positions with libz while copying stored bytes or a match.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Raw = codec.RawDeflateIncrementalFixedLiteralDecoder;
const Auto = codec.ZlibOrGzipIncrementalDecoder;
const Mark = codec.DecodeMark;

const Block = enum(u2) { stored, fixed, dynamic };
const Schedule = struct { input_max: usize, output_max: usize };
const max_output_chunk = 7;
const schedules = [_]Schedule{
    .{ .input_max = 1, .output_max = 1 },
    .{ .input_max = 3, .output_max = max_output_chunk },
    .{ .input_max = std.math.maxInt(usize), .output_max = 5 },
};
const Counts = struct {
    runs: usize = 0,
    stored: usize = 0,
    matches: usize = 0,
    continued_matches: usize = 0,
};

pub fn main(init: std.process.Init) !void {
    var plain: [8192]u8 = undefined;
    for (&plain, 0..) |*byte, i| byte.* = "abc"[i % 3];
    var history: [Raw.required_history_len]u8 = undefined;
    var counts: Counts = .{};
    const formats = .{
        .{ reference.Wrapper.raw, Raw, 0 },
        .{ reference.Wrapper.zlib, codec.ZlibIncrementalDecoder, 2 },
        .{ reference.Wrapper.gzip, codec.GzipIncrementalDecoder, 10 },
    };
    inline for (formats) |format| {
        for (std.enums.values(Block)) |block| {
            const size: usize = switch (block) {
                .stored => 31,
                .fixed => 900,
                .dynamic => plain.len,
            };
            var buffer: [1024]u8 = undefined;
            const wire = try encodeReference(format[0], block, plain[0..size], &buffer);
            const header_len = format[2];
            if (wire.len <= header_len or (wire[header_len] >> 1) & 3 != @intFromEnum(block))
                return error.UnexpectedReferenceBlockType;
            for (schedules) |schedule| {
                try check(format[1], format[0], block, schedule, &history, wire, plain[0..size], &counts);
                if (format[0] != .raw)
                    try check(Auto, format[0], block, schedule, &history, wire, plain[0..size], &counts);
            }
        }
    }

    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try stdout.interface.print(
        "deflate_decode_mark_interop_ok zlib={s} runs={d} stored_marks={d} match_marks={d} continued_matches={d}\n",
        .{ std.mem.span(C.zlibVersion()), counts.runs, counts.stored, counts.matches, counts.continued_matches },
    );
    try stdout.interface.flush();
}

fn encodeReference(wrapper: reference.Wrapper, block: Block, plain: []const u8, output: []u8) ![]const u8 {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    const level: c_int = if (block == .stored) 0 else 6;
    const strategy = if (block == .fixed) C.Z_FIXED else C.Z_DEFAULT_STRATEGY;
    if (C.deflateInit2_(&stream, level, C.Z_DEFLATED, reference.bits(wrapper), 8, strategy, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&stream);
    stream.next_in = @constCast(plain.ptr);
    stream.avail_in = @intCast(plain.len);
    stream.next_out = output.ptr;
    stream.avail_out = @intCast(output.len);
    if (C.deflate(&stream, C.Z_FINISH) != C.Z_STREAM_END or stream.total_in != plain.len)
        return error.LibzDeflate;
    return output[0..stream.total_out];
}

fn check(comptime Decoder: type, wrapper: reference.Wrapper, block: Block, schedule: Schedule, history: []u8, wire: []const u8, plain: []const u8, counts: *Counts) !void {
    errdefer std.debug.print("decode mark interop failed decoder={s} wrapper={s} block={s} input={d} output={d}\n", .{
        @typeName(Decoder), @tagName(wrapper), @tagName(block), schedule.input_max, schedule.output_max,
    });
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, reference.bits(wrapper), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&stream);
    const options: Decoder.Options = .{ .track_symbol_positions = true, .expected_output_len = plain.len };
    var decoder = if (Decoder == Raw) try Raw.initWithHistory(options, history) else try Decoder.init(options, history);
    if (decoder.decodeMark() != null) return error.MarkBeforeDecode;

    var consumed: usize = 0;
    var produced: usize = 0;
    var ref_done = false;
    var vort_done = false;
    var previous_match: ?codec.BlockBoundaryPosition = null;
    var run: Counts = .{};
    while (!ref_done or !vort_done) {
        var ref_output: [max_output_chunk]u8 = undefined;
        var vort_output: [max_output_chunk]u8 = undefined;
        const limit = @min(schedule.output_max, plain.len - produced);
        const capacity = @max(limit, 1); // Let each decoder consume its end marker or footer.
        const ref_len = if (ref_done) 0 else try readReference(&stream, wire, schedule.input_max, ref_output[0..capacity], &ref_done);
        const vort_len = if (vort_done) 0 else try readVort(&decoder, wire, schedule.input_max, vort_output[0..capacity], &consumed, &vort_done);
        if (ref_len != limit or vort_len != limit or
            !std.mem.eql(u8, ref_output[0..ref_len], plain[produced..][0..limit]) or
            !std.mem.eql(u8, vort_output[0..vort_len], plain[produced..][0..limit])) return error.InflatePlaintext;
        produced += limit;

        // After some match bytes have been emitted, both decoders are working
        // on the same complete Huffman code pair. At other Huffman stops their
        // pending symbols can differ because they read ahead differently.
        const expected = referenceMark(&stream) orelse continue;
        const actual = decoder.decodeMark();
        if (!std.meta.eql(@as(?Mark, expected), actual)) {
            std.debug.print("mark mismatch at output={d} expected={any} actual={any}\n", .{ produced, expected, actual });
            return error.DecodeMarkMismatch;
        }
        switch (expected) {
            .stored => run.stored += 1,
            .symbol => |symbol| {
                run.matches += 1;
                if (std.meta.eql(previous_match, @as(?codec.BlockBoundaryPosition, symbol.start))) run.continued_matches += 1;
                previous_match = symbol.start;
            },
        }
    }
    if (stream.total_in != wire.len or stream.total_out != plain.len or consumed != wire.len or produced != plain.len)
        return error.InflateProgress;
    if (decoder.decodeMark() != null) return error.MarkAfterDecode;
    try decoder.finish();
    if (block == .stored and run.stored == 0) return error.MissingStoredMarks;
    if (block != .stored and run.continued_matches == 0) return error.MissingContinuedMatchMarks;
    counts.runs += 1;
    counts.stored += run.stored;
    counts.matches += run.matches;
    counts.continued_matches += run.continued_matches;
}

fn readReference(stream: *C.z_stream, wire: []const u8, input_max: usize, output: []u8, done: *bool) !usize {
    stream.next_out = output.ptr;
    stream.avail_out = @intCast(output.len);
    while (stream.avail_out != 0) {
        const before_in = stream.total_in;
        const before_out = stream.total_out;
        const input = wire[before_in..];
        stream.next_in = @constCast(input.ptr);
        stream.avail_in = @intCast(@min(input_max, input.len));
        switch (C.inflate(stream, C.Z_NO_FLUSH)) {
            C.Z_OK, C.Z_BUF_ERROR => {},
            C.Z_STREAM_END => {
                done.* = true;
                break;
            },
            else => return error.LibzInflate,
        }
        if (stream.total_in == before_in and stream.total_out == before_out)
            return error.LibzInflateNoProgress;
    }
    return output.len - stream.avail_out;
}

fn readVort(decoder: anytype, wire: []const u8, input_max: usize, output: []u8, consumed: *usize, done: *bool) !usize {
    var written: usize = 0;
    while (written < output.len) {
        const unread = wire[consumed.*..];
        const input = unread[0..@min(input_max, unread.len)];
        const step = try decoder.step(input, output[written..]);
        if (step.progress.input_read > input.len or step.progress.output_written > output.len - written)
            return error.VortInflateProgress;
        consumed.* += step.progress.input_read;
        written += step.progress.output_written;
        if (step.status == .done) {
            done.* = true;
            break;
        }
        if (step.progress.input_read == 0 and step.progress.output_written == 0)
            return error.VortInflateNoProgress;
    }
    return written;
}

fn referenceMark(stream: *C.z_stream) ?Mark {
    const mark = C.inflateMark(stream);
    const bits_back = @divFloor(mark, 1 << 16);
    const carried: usize = @intCast(mark & 0xffff);
    if (carried == 0) return null;
    const cursor = stream.total_in * 8 - @as(c_ulong, @intCast(stream.data_type & 63));
    if (bits_back == -1) return .{ .stored = .{
        .next = position(cursor, stream.total_out),
        .remaining = carried,
    } };
    return .{ .symbol = .{
        .start = position(cursor - @as(c_ulong, @intCast(bits_back)), stream.total_out - carried),
        .bits_read = @intCast(bits_back),
        .emitted = carried,
    } };
}

fn position(bits: usize, produced: usize) codec.BlockBoundaryPosition {
    return .{
        .compressed_byte_offset = bits / 8,
        .compressed_bit_offset = @truncate(bits),
        .decoded_offset = produced,
    };
}
