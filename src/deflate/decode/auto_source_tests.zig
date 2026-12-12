const std = @import("std");
const t = std.testing;
const Count = @import("../../core.zig").StreamCount;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Header = @import("../incremental/decoder/gzip_header_events.zig");
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const window_len = 32 * 1024;
const gzip_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const zlib_literal = "\x78\x01" ++ fixtures.literal ++ "\x00\x42\x00\x42";
const gzip_literal = gzip_header ++ fixtures.literal ++ "\x8b\x9e\xd9\xd3\x01\x00\x00\x00";
const zlib_stored = "\x78\x01" ++ fixtures.stored ++ "\x02\x4d\x01\x27";
const gzip_stored = gzip_header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00";
const zlib_empty = "\x78\x01\x03\x00\x00\x00\x00\x01";
const gzip_empty = gzip_header ++ "\x03\x00" ++ "\x00" ** 8;
const dictionary_frame = fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);

const Io = struct {
    input: []const u8,
    output: []u8,
    readable_end: ?usize = null,
    fail_read_at: ?usize = null,
    fail_write_at: ?usize = null,
    read_pos: usize = 0,
    write_pos: usize = 0,
    reads: usize = 0,
    writes: usize = 0,

    fn source(self: *Io, max_read_size: usize) Source {
        return .{ .context = self, .len = input_base + self.input.len, .read_at = readAt, .max_read_size = max_read_size };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 2 };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        const end = self.readable_end orelse self.input.len;
        if (offset != input_base + self.read_pos or dest.len == 0 or
            self.read_pos > end or dest.len > end - self.read_pos) return error.SourceReadFailed;
        if (self.fail_read_at == self.read_pos) {
            self.fail_read_at = null;
            return error.SourceReadFailed;
        }
        @memcpy(dest, self.input[self.read_pos..][0..dest.len]);
        self.read_pos += dest.len;
        return dest.len;
    }

    fn writeAt(raw: *anyopaque, offset: u64, data: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        if (offset != output_base + self.write_pos or data.len == 0 or
            data.len > self.output.len - self.write_pos) return error.SinkWriteFailed;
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
    try splitDetectionAndRetries(D, .zlib, zlib_stored);
    try splitDetectionAndRetries(D, .gzip, gzip_stored);
    try rejectedWindowAfterDetection(D);
    try tailContracts(D, .zlib, zlib_stored, zlib_literal, gzip_literal);
    try tailContracts(D, .gzip, gzip_stored, gzip_literal, zlib_literal);
    try dictionaryRecovery(D);
    try configuredDictionaries(D);
    try checksumFailure(D, .zlib, zlib_stored, 4, error.ChecksumMismatch);
    try checksumFailure(D, .gzip, gzip_stored, 8, error.ChecksumMismatch);
    try checksumFailure(D, .gzip, gzip_stored, 4, error.SizeMismatch);
}

pub fn detectedMemberContracts(comptime D: type) !void {
    try detectedMembers(D, .zlib, zlib_stored, zlib_empty, zlib_literal, gzip_literal);
    try detectedMembers(D, .gzip, gzip_stored, gzip_empty, gzip_literal, zlib_literal);
    try detectedDictionary(D);
}

const MemberHeaders = struct {
    indices: [3]Count = undefined,
    len: usize = 0,

    fn observe(context: ?*anyopaque, event: Header.Event) void {
        const self: *MemberHeaders = @ptrCast(@alignCast(context.?));
        if (event == .complete) {
            self.indices[self.len] = event.complete.member_index;
            self.len += 1;
        }
    }
};

fn detectedMembers(
    comptime D: type,
    comptime format: D.ZlibOrGzipFormat,
    comptime first: []const u8,
    comptime empty: []const u8,
    comptime last: []const u8,
    comptime tail: []const u8,
) !void {
    const Decoder = D.ZlibOrGzipSourceDecoder;
    const Checkpoint = D.ZlibOrGzipSourceMemberCheckpoint;
    const member_len = first.len + empty.len + last.len;
    const wire = first ++ empty ++ last ++ tail;
    const opts: Decoder.Options = .{
        .input_offset = input_base,
        .input_len = wire.len,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    };
    const first_point: Checkpoint = .{
        .format = format,
        .input_read = first.len,
        .output_written = 3,
        .member_offset = 0,
        .member_output = 3,
        .member_count = 1,
    };
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [4]u8 = @splat(0xa5);
    var io = Io{ .input = wire, .output = &output, .fail_read_at = 1, .fail_write_at = 1 };
    var headers = MemberHeaders{};
    const observer: Header.Observer = .{ .context = &headers, .on_event = MemberHeaders.observe };
    var decoder = try Decoder.init(opts, &history, &scratch);
    const sink = io.sink();
    try t.expectEqual(@as(?Checkpoint, null), decoder.detectedMemberCheckpoint());
    try t.expectError(error.SourceReadFailed, decoder.pumpToDetectedMemberBoundary(io.source(1), sink, observer));
    const source = io.source(scratch.len);
    try t.expectError(error.SinkWriteFailed, decoder.pumpToDetectedMemberBoundary(source, sink, observer));
    try t.expectEqual(@as(?Checkpoint, null), decoder.detectedMemberCheckpoint());
    try t.expectEqualStrings("a", output[0..io.write_pos]);

    const reads = io.reads;
    try t.expectEqual(Decoder.DetectedMemberResult{ .member_boundary = first_point }, try decoder.pumpToDetectedMemberBoundary(source, sink, observer));
    try t.expectEqual(@as(?Checkpoint, first_point), decoder.detectedMemberCheckpoint());
    try t.expectEqual(format == .gzip, decoder.memberCheckpoint() != null);
    try t.expectEqual(reads, io.reads);

    const empty_point: Checkpoint = .{
        .format = format,
        .input_read = first.len + empty.len,
        .output_written = 3,
        .member_offset = first.len,
        .member_output = 0,
        .member_count = 2,
    };
    const last_point: Checkpoint = .{
        .format = format,
        .input_read = member_len,
        .output_written = output.len,
        .member_offset = first.len + empty.len,
        .member_output = 1,
        .member_count = 3,
    };
    try t.expectEqual(Decoder.DetectedMemberResult{ .member_boundary = empty_point }, try decoder.pumpToDetectedMemberBoundary(source, sink, observer));
    try t.expectEqual(Decoder.DetectedMemberResult{ .member_boundary = last_point }, try decoder.pumpToDetectedMemberBoundary(source, sink, observer));
    const done = try decoder.pumpToDetectedMemberBoundary(source, sink, observer);
    try t.expect(done == .done);
    try expectComplete(&decoder, done.done, &io, @as(?D.ZlibOrGzipFormat, format), member_len, "abcA");
    const expected_headers: []const Count = if (format == .gzip) &.{ 0, 1, 2 } else &.{};
    try t.expectEqualSlices(Count, expected_headers, headers.indices[0..headers.len]);

    var restart_opts = opts;
    restart_opts.input_len = first.len - 1;
    try t.expectError(error.TruncatedFrame, Decoder.initAtDetectedMemberCheckpoint(restart_opts, &history, &scratch, first_point));
    restart_opts = opts;
    restart_opts.output_offset = std.math.maxInt(u64) - 2;
    try t.expectError(error.IntegerOverflow, Decoder.initAtDetectedMemberCheckpoint(restart_opts, &history, &scratch, first_point));
    restart_opts = opts;
    restart_opts.decode.max_members = 0;
    try t.expectError(error.OutputLimitExceeded, Decoder.initAtDetectedMemberCheckpoint(restart_opts, &history, &scratch, first_point));

    // This source rejects requests before the saved position and this sink
    // rejects writes into the already acknowledged prefix.
    io = .{ .input = wire, .output = &output, .read_pos = first.len, .write_pos = first_point.output_written };
    output[3] = 0xa5;
    headers = .{};
    var restarted = try Decoder.initAtDetectedMemberCheckpoint(opts, &history, &scratch, first_point);
    try t.expectEqual(@as(?Checkpoint, first_point), restarted.detectedMemberCheckpoint());
    try t.expectEqual(Decoder.DetectedMemberResult{ .member_boundary = empty_point }, try restarted.pumpToDetectedMemberBoundary(source, sink, observer));
    try t.expectEqual(Decoder.DetectedMemberResult{ .member_boundary = last_point }, try restarted.pumpToDetectedMemberBoundary(source, sink, observer));
    const resumed_done = try restarted.pumpToDetectedMemberBoundary(source, sink, observer);
    try t.expect(resumed_done == .done);
    try expectComplete(&restarted, resumed_done.done, &io, @as(?D.ZlibOrGzipFormat, format), member_len, "abcA");
    try t.expectEqualSlices(Count, if (format == .gzip) &.{ 1, 2 } else &.{}, headers.indices[0..headers.len]);

    // A later invalid footer cannot produce a new checkpoint even though
    // ordinary streaming delivery may already have emitted its plaintext.
    var damaged = (first ++ last).*;
    damaged[first.len + last.len - (if (format == .gzip) 8 else 4)] ^= 1;
    io = .{ .input = &damaged, .output = &output, .read_pos = first.len, .write_pos = first_point.output_written };
    restart_opts = opts;
    restart_opts.input_len = damaged.len;
    var invalid = try Decoder.initAtDetectedMemberCheckpoint(restart_opts, &history, &scratch, first_point);
    try t.expectError(error.ChecksumMismatch, invalid.pumpToDetectedMemberBoundary(io.source(scratch.len), sink, null));
    try t.expectEqual(@as(?Checkpoint, null), invalid.detectedMemberCheckpoint());
    try t.expectEqualStrings("abcA", &output);
}

fn detectedDictionary(comptime D: type) !void {
    const Decoder = D.ZlibOrGzipSourceDecoder;
    const Child = D.ZlibOrGzipIncrementalDecoder;
    const wire = zlib_stored ++ dictionary_frame.bytes[0..dictionary_frame.len];
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var output: [3 + fixtures.dictionary.len]u8 = undefined;
    @memcpy(output[0..3], "abc");
    const first_point: Decoder.DetectedMemberCheckpoint = .{
        .format = .zlib,
        .input_read = zlib_stored.len,
        .output_written = 3,
        .member_offset = 0,
        .member_output = 3,
        .member_count = 1,
    };
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .input_len = wire.len, .output_offset = output_base };
    const child = try Child.initWithDictionary(.{ .allow_concatenated = true }, &history, fixtures.dictionary);
    var decoder = try Decoder.initFromDecoderAtDetectedMemberCheckpoint(range, child, &scratch, first_point);
    var io = Io{ .input = wire, .output = &output, .read_pos = zlib_stored.len, .write_pos = 3 };
    const result = try decoder.pumpToDetectedMemberBoundary(io.source(scratch.len), io.sink(), null);
    try t.expect(result == .member_boundary);
    try t.expectEqual(@as(Count, wire.len), result.member_boundary.input_read);
    try t.expectEqual(@as(Count, 2), result.member_boundary.member_count);
    try t.expectEqualStrings("abc" ++ fixtures.dictionary, &output);
}

fn rejectedWindowAfterDetection(comptime D: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var io = Io{ .input = zlib_literal, .output = &.{} };
    var decoder = try D.ZlibOrGzipSourceDecoder.init(.{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .max_zlib_window_bits = 14 },
    }, &history, &scratch);
    try expectTerminalFailure(&decoder, &io, 1, error.OutputLimitExceeded);
    try t.expectEqual(@as(Count, 2), decoder.snapshot().input_read);
    try t.expectEqual(@as(usize, 1), decoder.decodeSnapshot().last_step_progress.input_read);
    try t.expectEqual(@as(usize, 2), io.read_pos);
    try t.expectEqual(@as(usize, 0), io.writes);
}

fn expectComplete(decoder: anytype, result: anytype, io: *const Io, format: anytype, input_len: usize, plain: []const u8) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .output_written = plain.len,
        .next_input_offset = input_base + input_len,
        .next_output_offset = output_base + plain.len,
    }, result);
    const state = decoder.snapshot();
    try t.expect(state.done);
    try t.expectEqual(@as(Count, plain.len), state.decoded_output);
    try t.expectEqual(@as(Count, plain.len), state.output_written);
    try t.expectEqual(@as(usize, 0), state.pending_output);
    try t.expectEqual(@as(Count, io.read_pos), state.input_read + @as(Count, state.buffered_input));
    try t.expectEqual(format, decoder.decodeSnapshot().format);
    try t.expectEqualStrings(plain, io.output[0..io.write_pos]);
}

fn expectTerminalFailure(decoder: anytype, io: *Io, quantum: usize, expected: anyerror) !void {
    const source = io.source(quantum);
    const sink = io.sink();
    try t.expectError(expected, decoder.pump(source, sink));
    const failed = decoder.snapshot();
    const reads = io.reads;
    const writes = io.writes;
    try t.expect(!failed.done);
    try t.expectError(expected, decoder.pump(source, sink));
    try t.expectEqual(failed, decoder.snapshot());
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);
}

fn splitDetectionAndRetries(comptime D: type, format: D.ZlibOrGzipFormat, comptime wire: []const u8) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [3]u8 = undefined;
    var io = Io{ .input = wire, .output = &decoded, .fail_read_at = 1, .fail_write_at = 1 };
    const sink = io.sink();
    var decoder = try D.ZlibOrGzipSourceDecoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);

    try t.expectError(error.SourceReadFailed, decoder.pump(io.source(1), sink));
    try t.expectEqual(@as(usize, 1), io.read_pos);
    try t.expectEqual(@as(Count, 1), decoder.snapshot().input_read);
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, null), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(usize, 0), io.writes);

    const source = io.source(scratch.len);
    try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
    const paused = decoder.snapshot();
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, format), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(Count, 1), paused.output_written);
    try t.expect(paused.pending_output > 0);
    try t.expectEqual(paused.decoded_output, paused.output_written + @as(Count, paused.pending_output));
    try t.expectEqualStrings("a", decoded[0..io.write_pos]);

    const reads = io.reads;
    const result = try decoder.pump(source, sink);
    try expectComplete(&decoder, result, &io, @as(?D.ZlibOrGzipFormat, format), wire.len, "abc");
    try t.expectEqual(reads, io.reads);
    const writes = io.writes;
    try t.expectEqual(result, try decoder.pump(source, sink));
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);
}

fn tailContracts(
    comptime D: type,
    format: D.ZlibOrGzipFormat,
    comptime first: []const u8,
    comptime same: []const u8,
    comptime other: []const u8,
) !void {
    const Decoder = D.ZlibOrGzipSourceDecoder;
    const offsets: Decoder.Options = .{ .input_offset = input_base, .output_offset = output_base };
    const expected_format: ?D.ZlibOrGzipFormat = format;
    const same_wire = first ++ same;
    const mixed_wire = first ++ other;
    const joined = first ++ same ++ other;
    var history: [window_len]u8 = undefined;
    var scratch: [joined.len]u8 = undefined;
    var decoded: [4]u8 = undefined;

    for ([_][]const u8{ same_wire, mixed_wire }) |wire| {
        var io = Io{ .input = wire, .output = &decoded };
        var decoder = try Decoder.init(offsets, &history, &scratch);
        const result = try decoder.pump(io.source(scratch.len), io.sink());
        try expectComplete(&decoder, result, &io, expected_format, first.len, "abc");
        try t.expectEqual(wire.len, io.read_pos);
    }

    var io = Io{ .input = joined, .output = &decoded };
    var concatenated_options = offsets;
    concatenated_options.decode.allow_concatenated = true;
    var concatenated = try Decoder.init(concatenated_options, &history, &scratch);
    const joined_result = try concatenated.pump(io.source(1), io.sink());
    try expectComplete(&concatenated, joined_result, &io, expected_format, same_wire.len, "abcA");

    // With a one-byte read boundary the suffix is unbuffered. The source
    // length is sufficient to reject it without a callback past the footer.
    io = .{ .input = mixed_wire, .output = &decoded, .readable_end = first.len };
    var strict_options = offsets;
    strict_options.decode.allow_trailing_data = false;
    var strict = try Decoder.init(strict_options, &history, &scratch);
    try expectTerminalFailure(&strict, &io, 1, error.TrailingData);
    try t.expectEqual(first.len, io.read_pos);
    try t.expectEqual(first.len, io.reads);
    try t.expectEqualStrings("abc", decoded[0..io.write_pos]);

    const Child = D.ZlibOrGzipIncrementalDecoder;
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .input_len = first.len, .output_offset = output_base };
    var used = try Child.init(.{}, &history);
    _ = try used.step(first[0..1], &.{});
    try t.expectError(error.InvalidStreamState, Decoder.initFromDecoder(range, used, &scratch));
    const child = try Child.init(.{ .expected_output_len = 3 }, &history);
    var bounded = try Decoder.initFromDecoder(range, child, &scratch);
    io = .{ .input = mixed_wire, .output = &decoded, .readable_end = first.len };
    const bounded_result = try bounded.pump(io.source(scratch.len), io.sink());
    try expectComplete(&bounded, bounded_result, &io, expected_format, first.len, "abc");
    try t.expectEqual(first.len, io.read_pos);
}

fn dictionaryRecovery(comptime D: type) !void {
    const members = zlib_literal ++ dictionary_frame.bytes[0..dictionary_frame.len];
    const wire = members ++ "tail";
    const plain = "A" ++ fixtures.dictionary;
    var history: [window_len]u8 = undefined;
    const supplied = history[window_len - fixtures.dictionary.len ..];
    @memcpy(supplied, fixtures.dictionary);
    var scratch: [wire.len]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &decoded };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try D.ZlibOrGzipSourceDecoder.init(.{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    }, &history, &scratch);

    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, .zlib), decoder.decodeSnapshot().format);
    const paused = decoder.snapshot();
    try t.expectEqual(@as(Count, zlib_literal.len + 6), paused.input_read);
    try t.expectEqual(wire.len - zlib_literal.len - 6, paused.buffered_input);
    try t.expectEqualStrings("A", decoded[0..io.write_pos]);

    try t.expectError(error.InvalidBlockPlan, decoder.provideDictionary(std.mem.asBytes(&decoder)[0..fixtures.dictionary.len]));
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong"));
    const reads = io.reads;
    const writes = io.writes;
    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(paused, decoder.snapshot());
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);

    // One-shot seeding copies the useful suffix even when it overlaps history.
    try decoder.provideDictionary(supplied);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    const result = try decoder.pump(source, sink);
    try expectComplete(&decoder, result, &io, @as(?D.ZlibOrGzipFormat, .zlib), members.len, plain);
    try t.expectEqual(reads, io.reads);
}

fn configuredDictionaries(comptime D: type) !void {
    const Decoder = D.ZlibOrGzipSourceDecoder;
    const Child = D.ZlibOrGzipIncrementalDecoder;
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .output_offset = output_base };
    const wire = dictionary_frame.slice();
    var history: [window_len]u8 = undefined;
    var scratch: [8]u8 = undefined;
    var dictionary = fixtures.dictionary[0..fixtures.dictionary.len].*;
    const prepared = D.ZlibPreparedDictionary.init(&dictionary);
    var entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.preparedEntry(prepared)};
    const set = D.ZlibDictionarySet.fromEntries(&entries);
    var decoded: [fixtures.dictionary.len]u8 = undefined;

    for ([_]enum { bytes, prepared, set }{ .bytes, .prepared, .set }) |kind| {
        const child = switch (kind) {
            .bytes => try Child.initWithDictionary(.{}, &history, &dictionary),
            .prepared => try Child.initWithPreparedDictionary(.{}, &history, prepared),
            .set => try Child.initWithDictionarySet(.{}, &history, set),
        };
        try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, &dictionary));
        if (kind == .set)
            try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, std.mem.asBytes(&entries)));
        var decoder = try Decoder.initFromDecoder(range, child, &scratch);
        var io = Io{ .input = wire, .output = &decoded };
        const result = try decoder.pump(io.source(3), io.sink());
        try expectComplete(&decoder, result, &io, @as(?D.ZlibOrGzipFormat, .zlib), wire.len, fixtures.dictionary);
    }
}

fn checksumFailure(comptime D: type, format: D.ZlibOrGzipFormat, comptime fixture: []const u8, from_end: usize, expected: anyerror) !void {
    var wire = fixture[0..fixture.len].*;
    wire[wire.len - from_end] ^= 1;
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [3]u8 = undefined;
    var io = Io{ .input = &wire, .output = &decoded, .fail_write_at = 1 };
    var decoder = try D.ZlibOrGzipSourceDecoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);

    // The full footer is buffered, but publication must precede validation.
    try t.expectError(error.SinkWriteFailed, decoder.pump(io.source(scratch.len), io.sink()));
    try t.expectEqual(wire.len, io.read_pos);
    try t.expectEqualStrings("a", decoded[0..io.write_pos]);
    try t.expectEqualStrings("", decoder.decodeSnapshot().last_error_name);
    try expectTerminalFailure(&decoder, &io, scratch.len, expected);
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, format), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(Count, decoded.len), decoder.snapshot().output_written);
    try t.expectEqualStrings("abc", decoded[0..io.write_pos]);
}
