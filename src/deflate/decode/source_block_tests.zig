const std = @import("std");
const t = std.testing;
const Position = @import("../incremental/block_boundary_position.zig").Position;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;

const input_offset: u64 = (1 << 32) + 19;
const output_offset: u64 = (1 << 33) + 27;
const stored = "\x00\x03\x00\xfc\xffABC"; // Nonfinal stored block.
const match = "\x03\x61\x00"; // Final fixed block, length 4 and distance 4.

const Io = struct {
    input: []const u8,
    output: []u8,
    read_pos: usize = 0,
    write_pos: usize = 0,
    reads: usize = 0,
    writes: usize = 0,
    fail_read_at: ?usize = null,
    fail_write_at: ?usize = null,

    fn source(self: *Io, quantum: usize) Source {
        return .{ .context = self, .len = input_offset + self.input.len, .read_at = readAt, .max_read_size = quantum };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 4 };
    }

    fn readAt(raw: *anyopaque, offset: u64, data: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        if (offset != input_offset + self.read_pos or data.len == 0 or data.len > self.input.len - self.read_pos)
            return error.SourceReadFailed;
        if (self.fail_read_at == self.read_pos) {
            self.fail_read_at = null;
            return error.SourceReadFailed;
        }
        @memcpy(data, self.input[self.read_pos..][0..data.len]);
        self.read_pos += data.len;
        return data.len;
    }

    fn writeAt(raw: *anyopaque, offset: u64, data: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        if (offset != output_offset + self.write_pos or data.len == 0 or data.len > self.output.len - self.write_pos)
            return error.SinkWriteFailed;
        if (self.fail_write_at == self.write_pos) {
            self.fail_write_at = null;
            return error.SinkWriteFailed;
        }
        self.output[self.write_pos] = data[0];
        self.write_pos += 1;
        return 1;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn contracts(comptime D: type) !void {
    const Deflate64 = @import("../../deflate64.zig");
    inline for (.{
        .{ D.RawDeflateSourceDecoder, D.RawDeflateIncrementalFixedLiteralDecoder },
        .{ Deflate64.SourceDecoder, Deflate64.IncrementalDecoder },
    }) |codec| {
        try retryBoundary(codec[0], codec[1].required_history_len);
        try beforeFirstBlock(codec[0], codec[1].required_history_len);
        try unreportedBoundary(codec[0], codec[1].required_history_len);
        try bufferedEob(codec[0], codec[1]);
        try retainedHeader(codec[0], codec[1].required_history_len);
    }
}

fn options(comptime Decoder: type, expected: ?u64) Decoder.Options {
    return .{ .input_offset = input_offset, .output_offset = output_offset, .expected_output_len = expected };
}

fn expectDone(result: anytype, compressed: usize, decoded: usize) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = compressed,
        .output_written = decoded,
        .next_input_offset = input_offset + compressed,
        .next_output_offset = output_offset + decoded,
    }, result);
}

fn retryBoundary(comptime Decoder: type, comptime window: usize) !void {
    const wire = stored ++ match ++ match ++ "trailing";
    const first_plain = "ABCABCX";
    var history: [window]u8 = @splat(0xa5);
    var scratch: [wire.len]u8 = undefined;
    var output: [first_plain.len + 4]u8 = @splat(0xa5);
    var io = Io{ .input = wire, .output = &output, .fail_write_at = 1 };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(Decoder, first_plain.len), &history, &scratch);

    try t.expectError(error.SinkWriteFailed, decoder.pumpToBlockBoundary(source, sink));
    const pending = decoder.snapshot();
    try t.expectEqual(@as(u64, stored.len), pending.input_read);
    try t.expectEqual(@as(u64, 3), pending.decoded_output);
    try t.expectEqual(@as(u64, 1), pending.output_written);
    try t.expectEqual(@as(usize, 2), pending.pending_output);
    try t.expectEqual(@as(usize, 1), io.reads);
    try t.expectEqual(@as(usize, 2), io.writes);

    try t.expectError(error.InvalidStreamState, decoder.appendDictionary("X"));
    try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
    try t.expectEqual(pending, decoder.snapshot());
    try t.expectEqual(@as(usize, 1), io.reads);
    try t.expectEqual(@as(usize, 2), io.writes);

    const at: Position = .{ .compressed_byte_offset = stored.len, .decoded_offset = 3 };
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = at }, try decoder.pumpToBlockBoundary(source, sink));
    try t.expectEqual(@as(usize, 1), io.reads);
    try t.expectEqual(@as(usize, 4), io.writes);
    try t.expectEqualSlices(u8, "ABC" ++ "\xa5" ** (output.len - 3), &output);
    const delivered = decoder.snapshot();
    try t.expectEqual(@as(usize, 0), delivered.pending_output);
    try t.expectEqual(@as(usize, wire.len - stored.len), delivered.buffered_input);
    try t.expectError(error.InvalidBlockPlan, decoder.appendDictionary(history[3..4]));
    try decoder.appendDictionary("X");
    try t.expectEqual(delivered, decoder.snapshot());
    const first = try decoder.pump(source, sink);
    try expectDone(first, stored.len + match.len, first_plain.len);
    try t.expectEqual(@as(usize, 1), io.reads);
    try t.expectEqualSlices(u8, first_plain, output[0..first_plain.len]);
    try t.expectError(error.InvalidStreamState, decoder.appendDictionary("Y"));

    io.read_pos = @intCast(first.input_read);
    try decoder.nextStreamKeepHistory(.{ .input_offset = first.next_input_offset, .output_offset = first.next_output_offset });
    try decoder.appendDictionary("Y");
    const second = try decoder.pump(source, sink);
    try t.expectEqual(@as(u64, first.next_input_offset + match.len), second.next_input_offset);
    try t.expectEqual(@as(u64, first.next_output_offset + 4), second.next_output_offset);
    try t.expectEqualSlices(u8, first_plain ++ "BCXY", &output);
}

fn beforeFirstBlock(comptime Decoder: type, comptime window: usize) !void {
    var history: [window]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var output: [4]u8 = undefined;
    var io = Io{ .input = match, .output = &output };
    var decoder = try Decoder.init(options(Decoder, output.len), &history, &scratch);
    const before = decoder.snapshot();
    try t.expectError(error.InvalidBlockPlan, decoder.appendDictionary(std.mem.asBytes(&decoder.options)[0..1]));
    decoder.input_scratch = std.mem.asBytes(&decoder.options)[0..1];
    try t.expectError(error.InvalidBlockPlan, decoder.appendDictionary("ABC"));
    decoder.input_scratch = history[0..1];
    try t.expectError(error.InvalidBlockPlan, decoder.appendDictionary("ABC"));
    decoder.input_scratch = &scratch;
    try decoder.appendDictionary("ABC");
    try decoder.appendDictionary("X");
    try t.expectEqual(before, decoder.snapshot());

    const last = try decoder.pumpToBlockBoundary(io.source(1), io.sink());
    try t.expect(last == .done);
    try expectDone(last.done, match.len, output.len);
    try t.expectEqualSlices(u8, "ABCX", &output);
}

fn unreportedBoundary(comptime Decoder: type, comptime window: usize) !void {
    const wire = stored ++ "\x03\x00"; // An empty final fixed block.
    var history: [window]u8 = undefined;
    var scratch: [stored.len]u8 = undefined;
    var output: [3]u8 = undefined;
    var io = Io{ .input = wire, .output = &output, .fail_read_at = stored.len };
    var decoder = try Decoder.init(options(Decoder, output.len), &history, &scratch);
    try t.expectError(error.SourceReadFailed, decoder.pump(io.source(scratch.len), io.sink()));
    try t.expectEqual(@as(usize, output.len), io.write_pos);
    try t.expectError(error.InvalidStreamState, decoder.appendDictionary("X"));
    try expectDone(try decoder.pump(io.source(scratch.len), io.sink()), wire.len, output.len);
}

fn bufferedEob(comptime Decoder: type, comptime Raw: type) !void {
    // Six 9-bit literals leave seven EOB bits in the reservoir when the ring
    // span fills. The borrowed boundary step can consume EOB with empty input.
    const wire = "\x3a\x71\xf2\xd4\xe9\x33\x67\x01\x73\x02\x00";
    const plain = "\xc8\xc9\xca\xcb\xcc\xcdB";
    const at: Position = .{ .compressed_byte_offset = 8, .decoded_offset = 6 };
    var history: [Raw.required_history_len]u8 = @splat(0);
    const seed = history[0 .. history.len - 6];
    var raw = try Raw.initWithDictionary(.{}, &history, seed);
    const first = try raw.stepBorrowedToBlockBoundary(wire[0..8], history.len);
    try t.expectEqual(.need_output, first.status);
    try t.expect(!first.block_boundary);
    try t.expectEqualSlices(u8, plain[0..6], first.output);
    const checkpoint = try raw.stepBorrowedToBlockBoundary("", history.len);
    try t.expect(checkpoint.block_boundary);
    try t.expectEqual(@as(usize, 0), checkpoint.progress.input_read);
    try t.expectEqual(@as(usize, 0), checkpoint.progress.output_written);
    try t.expectEqual(at, raw.blockBoundaryPosition().?);

    var scratch: [8]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &output, .fail_read_at = 8 };
    var decoder = try Decoder.initWithDictionary(options(Decoder, plain.len), &history, &scratch, seed);
    const source = io.source(scratch.len);
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = at }, try decoder.pumpToBlockBoundary(source, io.sink()));
    try t.expectEqual(@as(usize, 1), io.reads);
    try t.expectError(error.SourceReadFailed, decoder.pumpToBlockBoundary(source, io.sink()));
    try decoder.appendDictionary("X");
    const last = try decoder.pumpToBlockBoundary(source, io.sink());
    try t.expect(last == .done);
    try expectDone(last.done, wire.len, plain.len);
    try t.expectEqualSlices(u8, plain, &output);
}

fn retainedHeader(comptime Decoder: type, comptime window: usize) !void {
    // Nonfinal fixed EOB at bit 10, then a reserved block header wholly in
    // retained bits. A second read would fail before exposing that bad header.
    var history: [window]u8 = undefined;
    var scratch: [2]u8 = undefined;
    var io = Io{ .input = "\x02\x1c\x00", .output = &.{}, .fail_read_at = 2 };
    var decoder = try Decoder.init(options(Decoder, 0), &history, &scratch);
    const source = io.source(scratch.len);
    const at: Position = .{ .compressed_byte_offset = 1, .compressed_bit_offset = 2, .decoded_offset = 0 };
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = at }, try decoder.pumpToBlockBoundary(source, io.sink()));
    try t.expectError(error.InvalidDeflateBlockType, decoder.pumpToBlockBoundary(source, io.sink()));
    try t.expectEqual(@as(usize, 1), io.reads);
}
