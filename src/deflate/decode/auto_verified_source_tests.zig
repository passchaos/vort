const std = @import("std");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");
const t = std.testing;

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const history_len = 32 * 1024;
const sentinel: u8 = 0xa5;
const first_plain = "abc";
const zlib_stored = "\x78\x01" ++ fixtures.stored ++ "\x02\x4d\x01\x27";
const zlib_literal = "\x78\x01" ++ fixtures.literal ++ "\x00\x42\x00\x42";
const gzip_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const gzip_stored = gzip_header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00";
const gzip_literal = gzip_header ++ fixtures.literal ++ "\x8b\x9e\xd9\xd3\x01\x00\x00\x00";
const dictionary_frame = fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);

const Io = struct {
    input: []const u8,
    output: []u8,
    read_pos: usize = 0,
    write_pos: usize = 0,
    read_stop: ?usize = null,
    write_stop: ?usize = null,
    reads: usize = 0,
    writes: usize = 0,

    fn source(self: *Io, quantum: usize) Source {
        return .{ .context = self, .len = input_base + self.input.len, .read_at = readAt, .max_read_size = quantum };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        const end = self.read_stop orelse self.input.len;
        if (offset != input_base + self.read_pos or self.read_pos >= end or
            dest.len == 0 or dest.len > self.input.len - self.read_pos) return error.SourceReadFailed;
        const amount = @min(dest.len, end - self.read_pos);
        @memcpy(dest[0..amount], self.input[self.read_pos..][0..amount]);
        self.read_pos += amount;
        return amount;
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        const end = self.write_stop orelse self.output.len;
        if (offset != output_base + self.write_pos or self.write_pos >= end or
            bytes.len == 0 or bytes.len > self.output.len - self.write_pos) return error.SinkWriteFailed;
        const amount = @min(bytes.len, end - self.write_pos);
        @memcpy(self.output[self.write_pos..][0..amount], bytes[0..amount]);
        self.write_pos += amount;
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn contracts(comptime D: type) !void {
    try rejectIgnoredChecks(D);
    try publishAndResume(D, .zlib, zlib_stored, zlib_literal);
    try publishAndResume(D, .gzip, gzip_stored, gzip_literal);
    try mixedSuffix(D, .zlib, zlib_stored, gzip_literal);
    try mixedSuffix(D, .gzip, gzip_stored, zlib_stored);
    try rejectMember(D, .zlib, zlib_stored, zlib_literal, 4, error.ChecksumMismatch);
    try rejectMember(D, .gzip, gzip_stored, gzip_literal, 8, error.ChecksumMismatch);
    try rejectMember(D, .gzip, gzip_stored, gzip_literal, 4, error.SizeMismatch);
    try rejectMember(D, .zlib, zlib_stored, zlib_literal, null, error.TruncatedFrame);
    try rejectMember(D, .gzip, gzip_stored, gzip_literal, null, error.TruncatedFrame);
    try dictionaryAndRestore(D);
}

fn options(comptime D: type) D.ZlibOrGzipVerifiedSourceDecoder.Options {
    return .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true },
    };
}

fn firstCheckpoint(comptime D: type, format: D.ZlibOrGzipFormat, first_len: usize) D.ZlibOrGzipVerifiedSourceDecoder.MemberCheckpoint {
    return .{
        .format = format,
        .input_read = first_len,
        .output_written = first_plain.len,
        .member_count = 1,
        .member_offset = 0,
        .member_output = first_plain.len,
    };
}

fn expectBoundary(decoder: anytype, result: anytype, saved: @TypeOf(result.member_boundary)) !void {
    try t.expectEqual(@as(@TypeOf(result), .{ .member_boundary = saved }), result);
    try t.expectEqual(@as(?@TypeOf(saved), saved), decoder.checkpoint());
    try t.expectEqual(saved.output_written, decoder.snapshot().complete_output_written);
    try t.expectEqual(@as(?@TypeOf(saved.format), saved.format), decoder.decodeSnapshot().format);
}

fn expectDone(decoder: anytype, result: anytype, input_len: usize, output_len: usize) !void {
    try t.expectEqual(@as(@TypeOf(result), .{
        .input_read = input_len,
        .output_written = output_len,
        .next_input_offset = input_base + input_len,
        .next_output_offset = output_base + output_len,
    }), result);
    const state = decoder.snapshot();
    try t.expect(state.done);
    try t.expectEqual(@as(u64, output_len), state.complete_output_written);
    try t.expectEqual(@as(usize, 0), state.pending_output);
}

fn rejectIgnoredChecks(comptime D: type) !void {
    const Decoder = D.ZlibOrGzipVerifiedSourceDecoder;
    const Child = D.ZlibOrGzipIncrementalDecoder;
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .output_offset = output_base };
    var history: [history_len]u8 = undefined;
    var input_scratch: [8]u8 = undefined;
    var member_scratch: [first_plain.len]u8 = undefined;
    inline for (.{ "ignore_zlib_adler", "ignore_gzip_crc32", "ignore_gzip_isize" }) |flag| {
        var opts = options(D);
        @field(opts.decode, flag) = true;
        try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, &member_scratch));
        const child = try Child.init(opts.decode, &history);
        try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, &input_scratch, &member_scratch));
        const saved = firstCheckpoint(D, .zlib, zlib_stored.len);
        try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoderAtCheckpoint(range, child, &input_scratch, &member_scratch, saved));
    }
}

fn publishAndResume(comptime D: type, format: D.ZlibOrGzipFormat, comptime first: []const u8, comptime second: []const u8) !void {
    const Decoder = D.ZlibOrGzipVerifiedSourceDecoder;
    const wire = first ++ second;
    const plain = first_plain ++ "A";
    const saved = firstCheckpoint(D, format, first.len);
    const finished: Decoder.MemberCheckpoint = .{
        .format = format,
        .input_read = wire.len,
        .output_written = plain.len,
        .member_count = 2,
        .member_offset = first.len,
        .member_output = 1,
    };
    var history: [history_len]u8 = undefined;
    var input_scratch: [wire.len]u8 = undefined;
    var small: [2]u8 = undefined;
    var member_scratch: [first_plain.len]u8 = undefined;
    var output: [plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = wire, .output = &output, .read_stop = 1, .write_stop = 1 };
    const source = io.source(1);
    const sink = io.sink();
    var decoder = try Decoder.init(options(D), &history, &input_scratch, &small);

    try t.expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(@as(u64, 1), decoder.snapshot().input_read);
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, null), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(usize, 0), io.writes);

    io.read_stop = null;
    try t.expectError(error.OutputTooSmall, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, format), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(?u64, first_plain.len), decoder.snapshot().required_member_scratch_len);
    try t.expectEqualStrings(first_plain[0..small.len], &small);
    try t.expectEqual(@as(usize, 0), io.writes);
    try decoder.replaceMemberScratch(&member_scratch);
    @memset(&small, sentinel);

    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, null));
    const pending = decoder.snapshot();
    try t.expectEqual(saved.input_read, pending.input_read);
    try t.expectEqual(@as(u64, 1), pending.output_written);
    try t.expectEqual(@as(u64, 0), pending.complete_output_written);
    try t.expectEqual(first_plain.len - 1, pending.pending_output);
    try t.expect(decoder.checkpoint() == null);
    try t.expectEqualStrings("a", output[0..io.write_pos]);
    try t.expect(std.mem.allEqual(u8, output[io.write_pos..], sentinel));

    const reads = io.reads;
    io.write_stop = null;
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), saved);
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(first_plain.len, io.write_pos);
    try t.expectEqualStrings(first_plain, output[0..io.write_pos]);
    try t.expect(std.mem.allEqual(u8, output[io.write_pos..], sentinel));
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), finished);
    try expectDone(&decoder, try decoder.pump(source, sink), wire.len, plain.len);
    try t.expectEqualStrings(plain, &output);

    var opts = options(D);
    opts.input_len = wire.len;
    opts.decode.expected_output_len = plain.len;
    opts.checkpoint = saved;
    var restored = try Decoder.init(opts, &history, &input_scratch, &member_scratch);
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, format), restored.decodeSnapshot().format);
    try t.expectEqual(@as(?Decoder.MemberCheckpoint, saved), restored.checkpoint());
    try t.expectEqual(saved.output_written, restored.snapshot().complete_output_written);
    io = .{ .input = wire, .output = &output, .read_pos = first.len, .write_pos = first_plain.len };
    @memset(output[first_plain.len..], sentinel);
    try expectDone(&restored, try restored.pump(io.source(1), io.sink()), wire.len, plain.len);
    try t.expectEqual(second.len, io.reads);
    try t.expectEqual(@as(?Decoder.MemberCheckpoint, finished), restored.checkpoint());
    try t.expectEqualStrings(plain, &output);
}

fn mixedSuffix(comptime D: type, format: D.ZlibOrGzipFormat, comptime first: []const u8, comptime other: []const u8) !void {
    const Decoder = D.ZlibOrGzipVerifiedSourceDecoder;
    const wire = first ++ other;
    const saved = firstCheckpoint(D, format, first.len);
    var history: [history_len]u8 = undefined;
    var input_scratch: [wire.len]u8 = undefined;
    var member_scratch: [first_plain.len]u8 = undefined;
    for ([_]bool{ false, true }) |allow_trailing_data| {
        var output: [first_plain.len + 1]u8 = @splat(sentinel);
        var io = Io{ .input = wire, .output = &output };
        var opts = options(D);
        opts.decode.allow_trailing_data = allow_trailing_data;
        var decoder = try Decoder.init(opts, &history, &input_scratch, &member_scratch);
        const source = io.source(input_scratch.len);
        const sink = io.sink();
        try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), saved);
        const writes = io.writes;
        if (allow_trailing_data) {
            try expectDone(&decoder, try decoder.pump(source, sink), first.len, first_plain.len);
        } else {
            const expected_error: Decoder.Error = switch (format) {
                .zlib => error.BadZlibHeader,
                .gzip => error.BadGzipHeader,
            };
            try t.expectError(expected_error, decoder.pump(source, sink));
        }
        try t.expectEqual(@as(?Decoder.MemberCheckpoint, saved), decoder.checkpoint());
        try t.expectEqual(@as(?D.ZlibOrGzipFormat, format), decoder.decodeSnapshot().format);
        try t.expectEqual(writes, io.writes);
        try t.expectEqualStrings(first_plain, output[0..io.write_pos]);
        try t.expectEqual(sentinel, output[first_plain.len]);
    }
}

fn rejectMember(
    comptime D: type,
    format: D.ZlibOrGzipFormat,
    comptime first: []const u8,
    comptime second: []const u8,
    corrupt_from_end: ?usize,
    expected_error: D.ZlibOrGzipVerifiedSourceDecoder.Error,
) !void {
    const Decoder = D.ZlibOrGzipVerifiedSourceDecoder;
    const wire = first ++ second;
    var damaged = wire.*;
    const damaged_len = if (corrupt_from_end) |offset| len: {
        damaged[damaged.len - offset] ^= 1;
        break :len damaged.len;
    } else damaged.len - 1;

    var history: [history_len]u8 = undefined;
    var input_scratch: [wire.len]u8 = undefined;
    var member_scratch: [first_plain.len]u8 = undefined;
    var output: [first_plain.len + 1]u8 = @splat(sentinel);
    var io = Io{ .input = damaged[0..damaged_len], .output = &output };
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(D), &history, &input_scratch, &member_scratch);
    const saved = firstCheckpoint(D, format, first.len);
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), saved);
    const writes = io.writes;

    try t.expectError(expected_error, decoder.pump(source, sink));
    const failed = decoder.snapshot();
    try t.expectEqual(saved.output_written, failed.output_written);
    try t.expectEqual(saved.output_written, failed.complete_output_written);
    try t.expectEqual(@as(usize, 0), failed.pending_output);
    try t.expectEqual(@as(?Decoder.MemberCheckpoint, saved), decoder.checkpoint());
    try t.expectEqualStrings(first_plain, output[0..io.write_pos]);
    try t.expectEqual(sentinel, output[first_plain.len]);

    const reads = io.reads;
    try t.expectError(expected_error, decoder.pump(source, sink));
    try t.expectEqual(failed, decoder.snapshot());
    try t.expectEqual(writes, io.writes);
    try t.expectEqual(reads, io.reads);
}

fn dictionaryAndRestore(comptime D: type) !void {
    const Decoder = D.ZlibOrGzipVerifiedSourceDecoder;
    const Child = D.ZlibOrGzipIncrementalDecoder;
    const wire = zlib_stored ++ dictionary_frame.bytes[0..dictionary_frame.len];
    const plain = first_plain ++ fixtures.dictionary;
    const saved = firstCheckpoint(D, .zlib, zlib_stored.len);
    var history: [history_len]u8 = undefined;
    var input_scratch: [wire.len]u8 = undefined;
    var member_scratch: [fixtures.dictionary.len]u8 = undefined;
    var output: [plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = wire, .output = &output };
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    var opts = options(D);
    opts.decode.expected_output_len = plain.len;
    var decoder = try Decoder.init(opts, &history, &input_scratch, &member_scratch);

    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), saved);
    const reads = io.reads;
    const writes = io.writes;
    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    try t.expectEqual(@as(?Decoder.MemberCheckpoint, saved), decoder.checkpoint());
    try t.expectEqual(writes, io.writes);
    try t.expect(std.mem.allEqual(u8, output[first_plain.len..], sentinel));
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong"));
    try decoder.provideDictionary(fixtures.dictionary);
    try t.expect(decoder.requiredDictionaryId() == null);
    const done = try decoder.pump(source, sink);
    try expectDone(&decoder, done, wire.len, plain.len);
    try t.expectEqual(reads, io.reads);
    try t.expectEqualStrings(plain, &output);

    const entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.entry(fixtures.dictionary)};
    const child = try Child.initWithDictionarySet(opts.decode, &history, D.ZlibDictionarySet.fromEntries(&entries));
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .input_len = wire.len, .output_offset = output_base };
    var restored = try Decoder.initFromDecoderAtCheckpoint(range, child, &input_scratch, &member_scratch, saved);
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, .zlib), restored.decodeSnapshot().format);
    try t.expectEqual(@as(?Decoder.MemberCheckpoint, saved), restored.checkpoint());
    io = .{ .input = wire, .output = &output, .read_pos = zlib_stored.len, .write_pos = first_plain.len };
    @memset(output[first_plain.len..], sentinel);
    try t.expectEqual(done, try restored.pump(io.source(1), io.sink()));
    try t.expectEqual(dictionary_frame.len, io.reads);
    try t.expectEqual(decoder.checkpoint(), restored.checkpoint());
    try t.expectEqualStrings(plain, &output);
}
