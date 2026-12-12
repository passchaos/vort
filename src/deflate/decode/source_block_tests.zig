const std = @import("std");
const t = std.testing;
const Position = @import("../incremental/block_boundary_position.zig").Position;
const Header = @import("../incremental/decoder/gzip_header_events.zig");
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

// zlib-ng 1.3.2, level 6 and Z_FIXED. Z_BLOCK separates two copies of
// wrapped_plain. The next block starts at raw bit 346 and matches history.
const wrapped_plain = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEF";
const two_fixed_blocks = "\x4a\x4c\x4a\x4e\x49\x4d\x4b\xcf\xc8\xcc\xca\xce\xc9\xcd\xcb\x2f" ++
    "\x28\x2c\x2a\x2e\x29\x2d\x2b\xaf\xa8\xac\x32\x30\x34\x32\x36\x31\x35\x33" ++
    "\xb7\xb0\x74\x74\x72\x76\x71\x75\x03\x2c\x91\x68\x95\x00";
const zlib_wire = "\x78\x01" ++ two_fixed_blocks ++ "\x2a\x77\x1d\x83";
const gzip_wire = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff" ++ two_fixed_blocks ++ "\xb7\x54\xbe\xe0\x54\x00\x00\x00";

pub fn wrappedContracts(comptime D: type) !void {
    const window = D.RawDeflateIncrementalFixedLiteralDecoder.required_history_len;
    inline for (.{
        .{ D.ZlibSourceDecoder, zlib_wire, 2, false, true },
        .{ D.GzipSourceDecoder, gzip_wire, 10, true, true },
        .{ D.ZlibOrGzipSourceDecoder, zlib_wire, 2, false, false },
        .{ D.ZlibOrGzipSourceDecoder, gzip_wire, 10, true, true },
    }) |variant| {
        try wrappedRestart(D.RawDeflateIncrementalFixedLiteralDecoder, variant[0], variant[1], variant[2], variant[3]);
        try wrappedNextMember(window, variant[0], variant[1], variant[2], variant[4]);
    }
    try wrappedDictionary(window, D.ZlibSourceDecoder);
    try wrappedDictionary(window, D.ZlibOrGzipSourceDecoder);
}

const HeaderLog = struct {
    starts: usize = 0,
    ends: usize = 0,

    fn observe(context: ?*anyopaque, event: Header.Event) void {
        const self: *HeaderLog = @ptrCast(@alignCast(context.?));
        switch (event) {
            .start => self.starts += 1,
            .complete => self.ends += 1,
            .field => {},
        }
    }
};

fn wrappedRestart(comptime Raw: type, comptime Decoder: type, wire: []const u8, header_len: usize, observe_gzip: bool) !void {
    const plain = wrapped_plain ++ wrapped_plain;
    const at: Position = .{ .compressed_byte_offset = header_len + 43, .compressed_bit_offset = 2, .decoded_offset = wrapped_plain.len };
    var history: [Raw.required_history_len]u8 = undefined;
    var scratch: [80]u8 = undefined;
    for ([_]usize{ 1, scratch.len }) |quantum| {
        var output: [plain.len]u8 = @splat(0xa5);
        var io = Io{ .input = wire, .output = &output };
        var headers = HeaderLog{};
        const observer: Header.Observer = .{ .on_event = HeaderLog.observe, .context = &headers };
        const source = io.source(quantum);
        const sink = io.sink();
        var decoder = try Decoder.init(.{
            .input_offset = input_offset,
            .output_offset = output_offset,
            .decode = .{ .expected_output_len = plain.len },
        }, &history, &scratch);
        var saved: [wrapped_plain.len]u8 = undefined;
        try t.expectError(error.InvalidStreamState, decoder.captureBlockRestart(&saved));
        if (quantum == 1) {
            io.fail_read_at = 1;
            try t.expectError(error.SourceReadFailed, decoder.pumpToBlockBoundary(source, sink, observer));
            try t.expectEqual(@as(usize, 0), io.write_pos);
        } else {
            io.fail_write_at = 5;
            try t.expectError(error.SinkWriteFailed, decoder.pumpToBlockBoundary(source, sink, observer));
            const paused = decoder.snapshot();
            try t.expectEqual(@as(u64, wrapped_plain.len), paused.decoded_output);
            try t.expectEqual(@as(u64, 5), paused.output_written);
            try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
            try t.expectError(error.InvalidStreamState, decoder.pumpToMemberBoundary(source, sink, observer));
            try t.expectError(error.InvalidStreamState, decoder.captureBlockRestart(&saved));
            try t.expectEqualDeep(paused, decoder.snapshot());
            try t.expectEqual(@as(usize, 1), io.reads);
        }
        try t.expectEqual(Decoder.BlockResult{ .block_boundary = at }, try decoder.pumpToBlockBoundary(source, sink, observer));
        try t.expectEqualSlices(u8, wrapped_plain, output[0..io.write_pos]);
        try t.expect(std.mem.allEqual(u8, output[io.write_pos..], 0xa5));
        try t.expectEqual(HeaderLog{ .starts = @intFromBool(observe_gzip), .ends = @intFromBool(observe_gzip) }, headers);
        try t.expectError(error.OutputTooSmall, decoder.captureBlockRestart(saved[0 .. saved.len - 1]));
        try t.expectError(error.InvalidBlockPlan, decoder.captureBlockRestart(scratch[0..saved.len]));
        const point = try decoder.captureBlockRestart(&saved);
        try t.expectEqual(at, point.position);
        try t.expectEqualSlices(u8, wrapped_plain, point.history);

        const done = try decoder.pumpToBlockBoundary(source, sink, observer);
        try t.expect(done == .done);
        try expectDone(done.done, wire.len, plain.len);
        try t.expectEqualSlices(u8, plain, &output);
        try t.expectError(error.InvalidStreamState, decoder.captureBlockRestart(&saved));

        var raw = try Raw.initWithHistory(.{ .allow_trailing_data = true }, &history);
        const byte = try @import("../../core.zig").stream_count.toLocal(at.compressed_byte_offset);
        const next_byte = try raw.restartAtBlockBoundary(point, wire[byte], .{ .allow_trailing_data = true, .expected_output_len = plain.len });
        try t.expectEqual(@as(u64, byte + 1), next_byte);
        var suffix: [wrapped_plain.len + 1]u8 = undefined;
        const decoded = try raw.step(wire[byte + 1 ..], &suffix);
        try t.expectEqual(.done, decoded.status);
        try t.expectEqualSlices(u8, wrapped_plain, suffix[0..decoded.progress.output_written]);
    }

    var damaged: [80]u8 = undefined;
    @memcpy(damaged[0..wire.len], wire);
    const footer_start = wire.len - (if (observe_gzip) @as(usize, 8) else 4);
    damaged[footer_start] ^= 1;
    var output: [plain.len]u8 = undefined;
    var io = Io{ .input = damaged[0..wire.len], .output = &output };
    var decoder = try Decoder.init(.{ .input_offset = input_offset, .output_offset = output_offset }, &history, &scratch);
    const source = io.source(scratch.len);
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = at }, try decoder.pumpToBlockBoundary(source, io.sink(), null));
    try t.expectError(error.ChecksumMismatch, decoder.pumpToBlockBoundary(source, io.sink(), null));
    try t.expectEqualSlices(u8, plain, &output);
}

fn wrappedNextMember(comptime window: usize, comptime Decoder: type, comptime wire: []const u8, header_len: usize, comptime pause_at_member: bool) !void {
    const both = wire ++ wire;
    var history: [window]u8 = undefined;
    var scratch: [both.len]u8 = undefined;
    var output: [4 * wrapped_plain.len]u8 = undefined;
    var io = Io{ .input = both, .output = &output };
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true },
    }, &history, &scratch);
    const source = io.source(scratch.len);
    const sink = io.sink();
    try t.expect((try decoder.pumpToBlockBoundary(source, sink, null)) == .block_boundary);
    if (pause_at_member) try t.expect((try decoder.pumpToMemberBoundary(source, sink, null)) == .member_boundary);
    const second: Position = .{
        .compressed_byte_offset = wire.len + header_len + 43,
        .compressed_bit_offset = 2,
        .decoded_offset = 3 * wrapped_plain.len,
    };
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = second }, try decoder.pumpToBlockBoundary(source, sink, null));
    var saved: [wrapped_plain.len]u8 = undefined;
    const point = try decoder.captureBlockRestart(&saved);
    try t.expectEqual(second, point.position);
    try t.expectEqualSlices(u8, wrapped_plain, point.history);
    try expectDone(try decoder.pump(source, sink), both.len, output.len);
    try t.expectEqualSlices(u8, wrapped_plain ** 4, &output);
}

fn wrappedDictionary(comptime window: usize, comptime Decoder: type) !void {
    // zlib Z_FIXED with a preset dictionary and Z_BLOCK after the first span.
    const dictionary = "catalog/unique-prefix:0123456789";
    const first = ":0123456789";
    const plain = first ++ dictionary ++ first;
    const wire = "\x78\x3f\xc4\xcf\x0a\xa4\x42\x62\x02\x96\x4c\xbc\x52\x00\xb6\xc8\x0f\x32";
    var history: [window]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &output };
    var decoder = try Decoder.init(.{ .input_offset = input_offset, .output_offset = output_offset }, &history, &scratch);
    const source = io.source(scratch.len);
    const sink = io.sink();
    try t.expectError(error.NeedDictionary, decoder.pumpToBlockBoundary(source, sink, null));
    try t.expectEqual(@as(?u32, 0xc4cf0aa4), decoder.requiredDictionaryId());
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("another dictionary"));
    try decoder.provideDictionary(dictionary);
    const event = try decoder.pumpToBlockBoundary(source, sink, null);
    try t.expect(event == .block_boundary);
    try t.expectEqual(@as(u64, first.len), event.block_boundary.decoded_offset);
    var saved: [dictionary.len + first.len]u8 = undefined;
    const point = try decoder.captureBlockRestart(&saved);
    try t.expectEqual(event.block_boundary, point.position);
    try t.expectEqualSlices(u8, dictionary ++ first, point.history);
    try expectDone(try decoder.pump(source, sink), wire.len, plain.len);
    try t.expectEqualSlices(u8, plain, &output);
    try t.expectEqual(@as(usize, 1), io.reads);
}

// zlib-ng infcover.c, a04670521df1c4274a23b7fc78478509838f74a2.
const empty_dynamic = "\x05\xc0\x21\x0d\x00\x00\x00\x80\xb0\xfe\x6d\x2f\x91\x6c";
const empty_fixed_blocks = "\x02\x08\x20\x80\x00\x03\x00";

pub fn headerContracts(comptime D: type) !void {
    const Deflate64 = @import("../../deflate64.zig");
    inline for (.{
        .{ D.RawDeflateSourceDecoder, D.RawDeflateIncrementalFixedLiteralDecoder.required_history_len },
        .{ Deflate64.SourceDecoder, Deflate64.IncrementalDecoder.required_history_len },
    }) |codec| {
        try rawHeaderRetry(codec[0], codec[1]);
        try rawEmptyHeaders(codec[0], codec[1]);
    }
}

fn expectHeader(result: anytype, bits: u64, decoded: u64) !void {
    try t.expectEqual(@TypeOf(result){ .block_header = .{
        .compressed_byte_offset = bits / 8,
        .compressed_bit_offset = @truncate(bits),
        .decoded_offset = decoded,
    } }, result);
}

fn rawHeaderRetry(comptime Decoder: type, comptime window: usize) !void {
    const wire = stored ++ "\x03\x00";
    var history: [window]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [3]u8 = undefined;
    var io = Io{ .input = wire, .output = &output, .fail_read_at = 0, .fail_write_at = 1 };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(Decoder, output.len), &history, &scratch);

    try t.expectError(error.SourceReadFailed, decoder.pumpToBlockHeaderEnd(source, sink));
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink), 40, 0);
    try t.expectEqual(@as(usize, 0), io.writes);
    try t.expectError(error.InvalidStreamState, decoder.appendDictionary("outside"));

    try t.expectError(error.SinkWriteFailed, decoder.pumpToBlockHeaderEnd(source, sink));
    const paused = decoder.snapshot();
    try t.expectEqual(@as(u64, 3), paused.decoded_output);
    try t.expectEqual(@as(u64, 1), paused.output_written);
    try t.expectEqual(@as(usize, 2), paused.pending_output);
    try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
    try t.expectError(error.InvalidStreamState, decoder.pumpToBlockBoundary(source, sink));
    try t.expectEqual(paused, decoder.snapshot());
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink), 67, 3);
    try expectDone(try decoder.pump(source, sink), wire.len, output.len);
    try t.expectEqualSlices(u8, "ABC", &output);
    try t.expectEqual(@as(usize, 2), io.reads);
}

fn rawEmptyHeaders(comptime Decoder: type, comptime window: usize) !void {
    var history: [window]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var io = Io{ .input = empty_fixed_blocks, .output = &.{} };
    var decoder = try Decoder.init(options(Decoder, 0), &history, &scratch);
    const source = io.source(1);
    const sink = io.sink();
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink), 3, 0);
    const block_end: Position = .{ .compressed_byte_offset = 1, .compressed_bit_offset = 2, .decoded_offset = 0 };
    try t.expectEqual(Decoder.BlockResult{ .block_boundary = block_end }, try decoder.pumpToBlockBoundary(source, sink));
    const reads = io.reads;
    const accepted = decoder.snapshot().input_read;
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink), 13, 0);
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(accepted, decoder.snapshot().input_read);
    for ([_]u64{ 23, 33, 43 }) |bits| {
        try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink), bits, 0);
    }
    try expectDone((try decoder.pumpToBlockHeaderEnd(source, sink)).done, empty_fixed_blocks.len, 0);

    io = .{ .input = empty_dynamic, .output = &.{} };
    decoder = try Decoder.init(options(Decoder, 0), &history, &scratch);
    try expectHeader(try decoder.pumpToBlockHeaderEnd(io.source(1), sink), 109, 0);
    try t.expectEqual(@as(usize, empty_dynamic.len), io.read_pos);
    try expectDone((try decoder.pumpToBlockHeaderEnd(io.source(1), sink)).done, empty_dynamic.len, 0);
    try t.expectEqual(@as(usize, empty_dynamic.len), io.reads);
    try t.expectEqual(@as(usize, 0), io.writes);

    io = .{ .input = empty_dynamic[0 .. empty_dynamic.len - 1], .output = &.{} };
    decoder = try Decoder.init(options(Decoder, 0), &history, &scratch);
    try t.expectError(error.TruncatedFrame, decoder.pumpToBlockHeaderEnd(io.source(1), sink));
}

pub fn wrappedHeaderContracts(comptime D: type) !void {
    const window = D.RawDeflateIncrementalFixedLiteralDecoder.required_history_len;
    inline for (.{
        .{ D.ZlibSourceDecoder, zlib_wire, 2, false },
        .{ D.GzipSourceDecoder, gzip_wire, 10, true },
        .{ D.ZlibOrGzipSourceDecoder, zlib_wire, 2, false },
        .{ D.ZlibOrGzipSourceDecoder, gzip_wire, 10, true },
    }) |variant| {
        try wrappedHeaderRetry(window, variant[0], variant[1], variant[2], variant[3]);
        try wrappedEmptyDynamicHeader(window, variant[0], variant[1][0..variant[2]], variant[3]);
    }
    try wrappedHeaderDictionary(window, D.ZlibSourceDecoder);
    try wrappedHeaderDictionary(window, D.ZlibOrGzipSourceDecoder);
}

fn wrappedHeaderRetry(comptime window: usize, comptime Decoder: type, comptime wire: []const u8, comptime header_len: usize, comptime gzip: bool) !void {
    const footer_len = if (gzip) 8 else 4;
    const plain = wrapped_plain ** 4;
    const both = wire ** 2;
    var history: [window]u8 = undefined;
    var scratch: [both.len]u8 = undefined;
    var output: [plain.len]u8 = @splat(0xa5);
    var io = Io{ .input = both, .output = &output, .fail_write_at = 5 };
    var headers = HeaderLog{};
    const observer: Header.Observer = .{ .on_event = HeaderLog.observe, .context = &headers };
    const source = io.source(scratch.len);
    const sink = io.sink();
    const opts: Decoder.Options = .{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true, .expected_output_len = plain.len, .max_output_len = plain.len },
    };
    var decoder = try Decoder.init(opts, &history, &scratch);
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink, observer), header_len * 8 + 3, 0);
    try t.expectEqual(@as(usize, 0), io.writes);
    try t.expectError(error.SinkWriteFailed, decoder.pumpToBlockHeaderEnd(source, sink, observer));
    const paused = decoder.snapshot();
    try t.expectEqual(@as(u64, wrapped_plain.len), paused.decoded_output);
    try t.expectEqual(@as(u64, 5), paused.output_written);
    try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
    try t.expectError(error.InvalidStreamState, decoder.pumpToBlockBoundary(source, sink, observer));
    try t.expectError(error.InvalidStreamState, decoder.pumpToDetectedMemberBoundary(source, sink, observer));
    try t.expectError(error.InvalidStreamState, decoder.pumpToMemberBoundary(source, sink, observer));
    try t.expectEqual(paused, decoder.snapshot());
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink, observer), header_len * 8 + 349, wrapped_plain.len);
    try t.expectEqualSlices(u8, wrapped_plain, output[0..io.write_pos]);
    try t.expect(std.mem.allEqual(u8, output[io.write_pos..], 0xa5));
    var saved: [wrapped_plain.len]u8 = undefined;
    try t.expectError(error.InvalidStreamState, decoder.captureBlockRestart(&saved));
    try t.expectEqual(HeaderLog{ .starts = @intFromBool(gzip), .ends = @intFromBool(gzip) }, headers);

    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink, observer), (wire.len + header_len) * 8 + 3, 2 * wrapped_plain.len);
    try expectDone(try decoder.pumpWithHeaderEvents(source, sink, observer), both.len, plain.len);
    try t.expectEqualSlices(u8, plain, &output);
    try t.expectEqual(HeaderLog{ .starts = if (gzip) 2 else 0, .ends = if (gzip) 2 else 0 }, headers);
    try t.expectEqual(@as(usize, 1), io.reads);

    var damaged = wire[0..wire.len].*;
    damaged[wire.len - footer_len] ^= 1;
    io = .{ .input = &damaged, .output = &output };
    decoder = try Decoder.init(.{ .input_offset = input_offset, .output_offset = output_offset }, &history, &scratch);
    const damaged_source = io.source(scratch.len);
    try expectHeader(try decoder.pumpToBlockHeaderEnd(damaged_source, sink, null), header_len * 8 + 3, 0);
    try expectHeader(try decoder.pumpToBlockHeaderEnd(damaged_source, sink, null), header_len * 8 + 349, wrapped_plain.len);
    try t.expectError(error.ChecksumMismatch, decoder.pumpToBlockHeaderEnd(damaged_source, sink, null));
    try t.expectEqualSlices(u8, wrapped_plain ** 2, output[0..io.write_pos]);
}

fn wrappedEmptyDynamicHeader(comptime window: usize, comptime Decoder: type, comptime prefix: []const u8, comptime gzip: bool) !void {
    const wire = prefix ++ empty_dynamic ++ if (gzip) "\x00" ** 8 else "\x00\x00\x00\x01";
    var history: [window]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var io = Io{ .input = wire, .output = &.{} };
    const source = io.source(1);
    const sink = io.sink();
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .decode = .{ .max_output_len = 0, .expected_output_len = 0 },
    }, &history, &scratch);
    io.fail_read_at = prefix.len + 2;
    try t.expectError(error.SourceReadFailed, decoder.pumpToBlockHeaderEnd(source, sink, null));
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink, null), prefix.len * 8 + 109, 0);
    try t.expectEqual(@as(usize, prefix.len + empty_dynamic.len), io.read_pos);
    try expectDone((try decoder.pumpToBlockHeaderEnd(source, sink, null)).done, wire.len, 0);
}

fn wrappedHeaderDictionary(comptime window: usize, comptime Decoder: type) !void {
    const dictionary = "catalog/unique-prefix:0123456789";
    const first = ":0123456789";
    const plain = first ++ dictionary ++ first;
    const wire = "\x78\x3f\xc4\xcf\x0a\xa4\x42\x62\x02\x96\x4c\xbc\x52\x00\xb6\xc8\x0f\x32";
    var history: [window]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &output };
    var decoder = try Decoder.init(.{ .input_offset = input_offset, .output_offset = output_offset }, &history, &scratch);
    const source = io.source(scratch.len);
    const sink = io.sink();
    try t.expectError(error.NeedDictionary, decoder.pumpToBlockHeaderEnd(source, sink, null));
    try t.expectEqual(@as(?u32, 0xc4cf0aa4), decoder.requiredDictionaryId());
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("another dictionary"));
    try decoder.provideDictionary(dictionary);
    try expectHeader(try decoder.pumpToBlockHeaderEnd(source, sink, null), 51, 0);
    try expectDone(try decoder.pump(source, sink), wire.len, plain.len);
    try t.expectEqualSlices(u8, plain, &output);
    try t.expectEqual(@as(usize, 1), io.reads);
}
