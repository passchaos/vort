const t = @import("std").testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const window_len = 32 * 1024;
const header = "\x78\x01";
const first = header ++ fixtures.stored ++ "\x02\x4d\x01\x27"; // abc
const empty = header ++ fixtures.empty_raw ++ "\x00\x00\x00\x01";
const last = header ++ fixtures.literal ++ "\x00\x42\x00\x42"; // A
const members = first ++ empty ++ last;

const Io = struct {
    input: []const u8,
    output: []u8,
    input_offset: u64 = input_base,
    output_offset: u64 = output_base,
    read_pos: usize = 0,
    write_pos: usize = 0,
    reads: usize = 0,
    writes: usize = 0,
    fail_read_at: ?usize = null,
    fail_write_at: ?usize = null,

    fn source(self: *Io, quantum: usize) Source {
        return .{
            .context = self,
            .len = self.input_offset + self.input.len,
            .read_at = readAt,
            .max_read_size = quantum,
        };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 2 };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        if (offset != self.input_offset + self.read_pos or dest.len == 0 or
            dest.len > self.input.len - self.read_pos) return error.SourceReadFailed;
        var amount = dest.len;
        if (self.fail_read_at) |fault| {
            if (self.read_pos == fault) {
                self.fail_read_at = null;
                return error.SourceReadFailed;
            }
            amount = @min(amount, fault - self.read_pos);
        }
        @memcpy(dest[0..amount], self.input[self.read_pos..][0..amount]);
        self.read_pos += amount;
        return amount;
    }

    fn writeAt(raw: *anyopaque, offset: u64, data: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        if (offset != self.output_offset + self.write_pos or data.len == 0 or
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
    const Decoder = D.ZlibSourceDecoder;
    try t.expect(Decoder.MemberCheckpoint != D.GzipSourceDecoder.MemberCheckpoint);
    try pauseAndRestore(Decoder);
    try retryIoBeforeBoundary(Decoder);
    try rejectIncompleteOrCorruptMember(Decoder);
    try dictionaryAfterBoundary(D);
    try restoreLimits(Decoder);
    try wideCheckpoint(Decoder);
}

fn options(comptime Decoder: type) Decoder.Options {
    return .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    };
}

fn firstCheckpoint(comptime Decoder: type) Decoder.MemberCheckpoint {
    return .{
        .input_read = first.len,
        .output_written = 3,
        .member_count = 1,
        .member_offset = 0,
        .member_output = 3,
    };
}

fn emptyCheckpoint(comptime Decoder: type) Decoder.MemberCheckpoint {
    return .{
        .input_read = first.len + empty.len,
        .output_written = 3,
        .member_count = 2,
        .member_offset = first.len,
        .member_output = 0,
    };
}

fn expectBoundary(decoder: anytype, result: anytype, expected: @TypeOf(result.member_boundary)) !void {
    try t.expect(result == .member_boundary);
    try t.expectEqual(expected, result.member_boundary);
    try t.expectEqual(@as(?@TypeOf(expected), expected), decoder.memberCheckpoint());
    const state = decoder.snapshot();
    try t.expect(!state.done);
    try t.expectEqual(expected.input_read, state.input_read);
    try t.expectEqual(expected.output_written, state.decoded_output);
    try t.expectEqual(expected.output_written, state.output_written);
    try t.expectEqual(@as(usize, 0), state.pending_output);
}

fn expectDone(decoder: anytype, result: anytype, input_read: u64, output_written: u64) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = input_read,
        .output_written = output_written,
        .next_input_offset = input_base + input_read,
        .next_output_offset = output_base + output_written,
    }, result);
    try t.expect(decoder.snapshot().done);
    try t.expect(decoder.memberCheckpoint() == null);
}

fn pauseAndRestore(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var restored_history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var restored_scratch: [5]u8 = undefined;
    var output: [4]u8 = undefined;
    var opts = options(Decoder);
    opts.input_len = members.len;
    opts.decode.expected_output_len = output.len;

    for ([_]usize{ 1, scratch.len }) |quantum| {
        opts.decode.allow_trailing_data = quantum != 1;
        var io = Io{ .input = members ++ "out of range", .output = &output };
        const source = io.source(quantum);
        const sink = io.sink();
        var decoder = try Decoder.init(opts, &history, &scratch);
        try t.expect(decoder.memberCheckpoint() == null);

        try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), firstCheckpoint(Decoder));
        try t.expectEqualStrings("abc", output[0..io.write_pos]);
        try t.expectEqual(if (quantum == 1) first.len else members.len, io.read_pos);
        try t.expectEqual(io.read_pos - first.len, decoder.snapshot().buffered_input);

        const writes = io.writes;
        const paused = try decoder.pumpToMemberBoundary(source, sink, null);
        try expectBoundary(&decoder, paused, emptyCheckpoint(Decoder));
        try t.expectEqual(writes, io.writes);

        var restored_opts = opts;
        restored_opts.checkpoint = paused.member_boundary;
        var restored = try Decoder.init(restored_opts, &restored_history, &restored_scratch);
        try t.expectEqual(@as(usize, 0), restored.snapshot().buffered_input);
        // The replacement callbacks have access only to data after the checkpoint.
        var remaining = Io{
            .input = last,
            .output = output[3..],
            .input_offset = input_base + paused.member_boundary.input_read,
            .output_offset = output_base + paused.member_boundary.output_written,
        };
        const remaining_source = remaining.source(quantum);
        const remaining_sink = remaining.sink();
        try expectBoundary(&restored, try restored.pumpToMemberBoundary(remaining_source, remaining_sink, null), .{
            .input_read = members.len,
            .output_written = output.len,
            .member_count = 3,
            .member_offset = first.len + empty.len,
            .member_output = 1,
        });
        const complete = try restored.pumpToMemberBoundary(remaining_source, remaining_sink, null);
        try t.expect(complete == .done);
        try expectDone(&restored, complete.done, members.len, output.len);
        try t.expectEqual(last.len, remaining.read_pos);
        try t.expectEqual(@as(usize, 1), remaining.writes);
        try t.expectEqualStrings("abcA", &output);
    }
}

fn retryIoBeforeBoundary(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var output: [4]u8 = undefined;
    var io = Io{
        .input = members,
        .output = &output,
        .fail_read_at = first.len - 1,
        .fail_write_at = 1,
    };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);

    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(@as(u64, 1), decoder.snapshot().output_written);
    try t.expectEqual(@as(usize, 2), decoder.snapshot().pending_output);
    try t.expectEqualStrings("a", output[0..io.write_pos]);
    try t.expect(decoder.memberCheckpoint() == null);

    try t.expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(@as(u64, first.len - 1), decoder.snapshot().input_read);
    try t.expectEqualStrings("abc", output[0..io.write_pos]);
    try t.expect(decoder.memberCheckpoint() == null);

    const writes = io.writes;
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), firstCheckpoint(Decoder));
    try t.expectEqual(writes, io.writes);
    try expectDone(&decoder, try decoder.pump(source, sink), members.len, output.len);
    try t.expectEqualStrings("abcA", &output);
}

fn rejectIncompleteOrCorruptMember(comptime Decoder: type) !void {
    var damaged = (first ++ last).*;
    damaged[damaged.len - 1] ^= 1;
    var history: [window_len]u8 = undefined;
    var scratch: [damaged.len]u8 = undefined;
    var output: [4]u8 = undefined;
    for ([_]struct { input: []const u8, expected: Decoder.Error }{
        .{ .input = &damaged, .expected = error.ChecksumMismatch },
        .{ .input = damaged[0 .. damaged.len - 1], .expected = error.TruncatedFrame },
    }) |case| {
        var io = Io{ .input = case.input, .output = &output };
        const source = io.source(scratch.len);
        const sink = io.sink();
        var decoder = try Decoder.init(options(Decoder), &history, &scratch);
        try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), firstCheckpoint(Decoder));
        try t.expectError(case.expected, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expect(decoder.memberCheckpoint() == null);
        try t.expectEqualStrings("abcA", output[0..io.write_pos]);
        const reads = io.reads;
        const writes = io.writes;
        try t.expectError(case.expected, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expectEqual(reads, io.reads);
        try t.expectEqual(writes, io.writes);
    }
}

fn dictionaryAfterBoundary(comptime D: type) !void {
    const Decoder = D.ZlibSourceDecoder;
    const frame = comptime fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);
    const wire = first ++ frame.bytes[0..frame.len];
    const plain = "abc" ++ fixtures.dictionary;
    var history: [window_len]u8 = undefined;
    var restored_history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var restored_scratch: [4]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var opts = options(Decoder);
    opts.decode.expected_output_len = output.len;
    var io = Io{ .input = wire, .output = &output };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(opts, &history, &scratch);
    const paused = try decoder.pumpToMemberBoundary(source, sink, null);
    try expectBoundary(&decoder, paused, firstCheckpoint(Decoder));
    try t.expect(decoder.requiredDictionaryId() == null);

    try t.expectError(error.NeedDictionary, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    try t.expectEqual(@as(u64, first.len + 6), decoder.snapshot().input_read);
    try t.expect(decoder.memberCheckpoint() == null);
    try t.expectEqualStrings("abc", output[0..io.write_pos]);
    const reads = io.reads;
    const writes = io.writes;
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong"));
    try t.expectError(error.NeedDictionary, decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);

    try decoder.provideDictionary(fixtures.dictionary);
    try t.expect(decoder.requiredDictionaryId() == null);
    const expected: Decoder.MemberCheckpoint = .{
        .input_read = wire.len,
        .output_written = output.len,
        .member_count = 2,
        .member_offset = first.len,
        .member_output = fixtures.dictionary.len,
    };
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), expected);
    try t.expectEqualStrings(plain, &output);

    const prepared = D.ZlibPreparedDictionary.init(fixtures.dictionary);
    const entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.preparedEntry(prepared)};
    const child = try D.ZlibIncrementalDecoder.initWithDictionarySet(opts.decode, &restored_history, D.ZlibDictionarySet.fromEntries(&entries));
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .input_len = wire.len, .output_offset = output_base };
    var restored = try Decoder.initFromDecoderAtCheckpoint(range, child, &restored_scratch, paused.member_boundary);
    var remaining = Io{
        .input = frame.slice(),
        .output = output[3..],
        .input_offset = input_base + paused.member_boundary.input_read,
        .output_offset = output_base + paused.member_boundary.output_written,
    };
    try expectBoundary(&restored, try restored.pumpToMemberBoundary(remaining.source(1), remaining.sink(), null), expected);
    try t.expect(restored.requiredDictionaryId() == null);
    try t.expectEqual(frame.len, remaining.read_pos);
    try t.expectEqual(fixtures.dictionary.len, remaining.write_pos);
    try t.expectEqualStrings(plain, &output);
}

fn restoreLimits(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    const saved = firstCheckpoint(Decoder);
    var opts = options(Decoder);
    opts.checkpoint = saved;
    opts.decode.allow_concatenated = false;
    try t.expectError(error.InvalidStreamState, Decoder.init(opts, &history, &scratch));
    opts.decode.allow_concatenated = true;
    opts.input_len = saved.input_read - 1;
    try t.expectError(error.TruncatedFrame, Decoder.init(opts, &history, &scratch));
    opts.input_len = null;

    var invalid = saved;
    invalid.input_read = header.len;
    opts.checkpoint = invalid;
    try t.expectError(error.InvalidStreamState, Decoder.init(opts, &history, &scratch));
    opts.checkpoint = saved;
    opts.output_offset = ~@as(u64, 0) - saved.output_written + 1;
    try t.expectError(error.IntegerOverflow, Decoder.init(opts, &history, &scratch));
    opts.output_offset = output_base;

    const cases = [_]struct { limit: enum { members, max_output, exact_output }, expected: Decoder.Error }{
        .{ .limit = .members, .expected = error.OutputLimitExceeded },
        .{ .limit = .max_output, .expected = error.OutputLimitExceeded },
        .{ .limit = .exact_output, .expected = error.SizeMismatch },
    };
    var output: [1]u8 = undefined;
    for (cases) |case| {
        var limited = opts;
        switch (case.limit) {
            .members => limited.decode.max_members = saved.member_count,
            .max_output => limited.decode.max_output_len = saved.output_written,
            .exact_output => limited.decode.expected_output_len = saved.output_written,
        }
        var decoder = try Decoder.init(limited, &history, &scratch);
        var remaining = Io{
            .input = empty ++ last,
            .output = &output,
            .input_offset = input_base + saved.input_read,
            .output_offset = output_base + saved.output_written,
        };
        const source = remaining.source(scratch.len);
        const sink = remaining.sink();
        if (case.limit != .members) {
            try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), emptyCheckpoint(Decoder));
        }
        try t.expectError(case.expected, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expect(decoder.memberCheckpoint() == null);
        try t.expectEqual(@as(usize, 0), remaining.writes);
    }
}

fn wideCheckpoint(comptime Decoder: type) !void {
    const saved_input: u64 = (1 << 38) + 7;
    const saved: Decoder.MemberCheckpoint = .{
        .input_read = saved_input,
        .output_written = (1 << 35) + 11,
        .member_count = (1 << 32) + 1,
        .member_offset = saved_input - first.len,
        .member_output = 3,
    };
    var history: [window_len]u8 = undefined;
    var scratch: [7]u8 = undefined;
    var output: [1]u8 = undefined;
    var opts = options(Decoder);
    opts.checkpoint = saved;
    opts.input_len = saved.input_read + last.len;
    opts.decode.max_members = saved.member_count + 1;
    opts.decode.expected_output_len = saved.output_written + 1;
    var remaining = Io{
        .input = last,
        .output = &output,
        .input_offset = input_base + saved.input_read,
        .output_offset = output_base + saved.output_written,
    };
    const source = remaining.source(1);
    const sink = remaining.sink();
    var decoder = try Decoder.init(opts, &history, &scratch);
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), .{
        .input_read = saved.input_read + last.len,
        .output_written = saved.output_written + 1,
        .member_count = saved.member_count + 1,
        .member_offset = saved.input_read,
        .member_output = 1,
    });
    try expectDone(&decoder, try decoder.pump(source, sink), saved.input_read + last.len, saved.output_written + 1);
    try t.expectEqualStrings("A", &output);
}
