const t = @import("std").testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Header = @import("../incremental/decoder/gzip_header_events.zig");
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const window_len = 32 * 1024;
const header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const first = header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00"; // abc
const empty = header ++ fixtures.empty_raw ++ "\x00" ** 8;
const last = header ++ fixtures.literal ++ "\x8b\x9e\xd9\xd3\x01\x00\x00\x00"; // A
const members = first ++ empty ++ last;
const plain = "abcA";

const Io = struct {
    input: []const u8,
    output: []u8,
    input_prefix: u64 = 0,
    output_prefix: u64 = 0,
    read_pos: usize = 0,
    write_pos: usize = 0,
    reads: usize = 0,
    writes: usize = 0,
    fail_read_at: ?usize = null,
    fail_write_at: ?usize = null,

    fn source(self: *Io, quantum: usize) Source {
        return .{
            .context = self,
            .len = input_base + self.input_prefix + self.input.len,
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
        if (offset != input_base + self.input_prefix + self.read_pos or
            dest.len == 0 or dest.len > self.input.len - self.read_pos) return error.SourceReadFailed;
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
        if (offset != output_base + self.output_prefix + self.write_pos or
            data.len == 0 or data.len > self.output.len - self.write_pos) return error.SinkWriteFailed;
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

const HeaderLog = struct {
    io: *const Io,
    member_index: u64,
    member_offset: u64,
    output_before_member: u64,
    events: usize = 0,
    failure: ?anyerror = null,

    fn observer(self: *HeaderLog) Header.Observer {
        return .{ .context = self, .on_event = receive };
    }

    fn receive(raw: ?*anyopaque, event: Header.Event) void {
        const self: *HeaderLog = @ptrCast(@alignCast(raw.?));
        if (self.failure == null) self.check(event) catch |err| {
            self.failure = err;
        };
        self.events += 1;
    }

    fn check(self: *const HeaderLog, event: Header.Event) !void {
        try t.expectEqual(self.output_before_member, self.io.output_prefix + self.io.write_pos);
        switch (event) {
            .start => |start| {
                try t.expectEqual(@as(usize, 0), self.events);
                try t.expectEqual(self.member_index, start.member_index);
                try t.expectEqual(self.member_offset, start.member_offset);
            },
            .complete => |complete| {
                try t.expectEqual(@as(usize, 1), self.events);
                try t.expectEqual(self.member_index, complete.member_index);
                try t.expectEqual(self.member_offset + header.len, complete.header_end_offset);
            },
            .field => return error.UnexpectedHeaderField,
        }
    }

    fn expectEvents(self: *const HeaderLog, count: usize) !void {
        if (self.failure) |err| return err;
        try t.expectEqual(count, self.events);
    }
};

pub fn contracts(comptime D: type) !void {
    inline for (.{ D.GzipSourceDecoder, D.ZlibOrGzipSourceDecoder }) |Decoder| {
        try pauseAndResume(Decoder);
        try retryBeforeBoundary(Decoder);
        try rejectBadFooter(Decoder);
        try restoreValidation(Decoder);
        try cumulativeLimits(Decoder);
        try wideCheckpoint(Decoder);
        try trailingData(Decoder);
    }
    try padding(D.GzipSourceDecoder);
    try autoZlib(D.ZlibOrGzipSourceDecoder);
}

fn options(comptime Decoder: type) Decoder.Options {
    return .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true },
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

fn expectBoundary(decoder: anytype, result: anytype, expected: @TypeOf(result.member_boundary)) !void {
    try t.expectEqual(@as(@TypeOf(result), .{ .member_boundary = expected }), result);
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

fn expectMemberDone(decoder: anytype, result: anytype, input_read: u64, output_written: u64) !void {
    try t.expect(result == .done);
    try expectDone(decoder, result.done, input_read, output_written);
}

fn pauseAndResume(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var restored_history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var restored_scratch: [7]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var opts = options(Decoder);
    opts.input_len = members.len;
    opts.decode.expected_output_len = plain.len;
    for ([_]usize{ 1, scratch.len }) |quantum| {
        var io = Io{ .input = members ++ last, .output = &output };
        const source = io.source(quantum);
        const sink = io.sink();
        var decoder = try Decoder.init(opts, &history, &scratch);
        var log = HeaderLog{ .io = &io, .member_index = 0, .member_offset = 0, .output_before_member = 0 };
        try t.expect(decoder.memberCheckpoint() == null);

        const pause = try decoder.pumpToMemberBoundary(source, sink, log.observer());
        try expectBoundary(&decoder, pause, firstCheckpoint(Decoder));
        try log.expectEvents(2);
        try t.expectEqualStrings("abc", output[0..io.write_pos]);
        try t.expectEqual(@as(u64, io.read_pos), pause.member_boundary.input_read + decoder.snapshot().buffered_input);
        try t.expectEqual(if (quantum == 1) first.len else members.len, io.read_pos);

        const writes = io.writes;
        log = .{ .io = &io, .member_index = 1, .member_offset = first.len, .output_before_member = 3 };
        const after_empty = try decoder.pumpToMemberBoundary(source, sink, log.observer());
        try expectBoundary(&decoder, after_empty, .{
            .input_read = first.len + empty.len,
            .output_written = 3,
            .member_count = 2,
            .member_offset = first.len,
            .member_output = 0,
        });
        try log.expectEvents(2);
        try t.expectEqual(writes, io.writes);

        // Start from the saved footer with fresh storage and no prefetched input.
        var restored_opts = opts;
        restored_opts.checkpoint = after_empty.member_boundary;
        var restored = try Decoder.init(restored_opts, &restored_history, &restored_scratch);
        try t.expectEqual(@as(usize, 0), restored.snapshot().buffered_input);
        io.read_pos = first.len + empty.len;
        log = .{ .io = &io, .member_index = 2, .member_offset = io.read_pos, .output_before_member = 3 };
        const after_last = try restored.pumpToMemberBoundary(source, sink, log.observer());
        try expectBoundary(&restored, after_last, .{
            .input_read = members.len,
            .output_written = plain.len,
            .member_count = 3,
            .member_offset = first.len + empty.len,
            .member_output = 1,
        });
        try log.expectEvents(2);
        try t.expectEqual(members.len, io.read_pos);
        try t.expectEqualStrings(plain, output[0..io.write_pos]);
        try expectDone(&restored, try restored.pump(source, sink), members.len, plain.len);

        // A caller can also restore the checkpoint and continue with pump.
        io.read_pos = first.len + empty.len;
        io.write_pos = 3;
        restored = try Decoder.init(restored_opts, &restored_history, &restored_scratch);
        try expectDone(&restored, try restored.pump(source, sink), members.len, plain.len);
        try t.expectEqualStrings(plain, output[0..io.write_pos]);
    }
}

fn retryBeforeBoundary(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var io = Io{
        .input = members,
        .output = &output,
        .fail_read_at = first.len - 1,
        .fail_write_at = 1,
    };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    var log = HeaderLog{ .io = &io, .member_index = 0, .member_offset = 0, .output_before_member = 0 };

    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, log.observer()));
    const pending = decoder.snapshot();
    try t.expectEqual(@as(u64, 1), pending.output_written);
    try t.expectEqual(@as(usize, 2), pending.pending_output);
    try t.expectEqualStrings("a", output[0..io.write_pos]);
    try t.expect(decoder.memberCheckpoint() == null);
    try log.expectEvents(2);

    try t.expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(source, sink, log.observer()));
    const before_footer_end = decoder.snapshot();
    try t.expectEqual(@as(u64, first.len - 1), before_footer_end.input_read);
    try t.expectEqual(@as(usize, 0), before_footer_end.pending_output);
    try t.expectEqualStrings("abc", output[0..io.write_pos]);
    try t.expect(decoder.memberCheckpoint() == null);
    const writes = io.writes;

    const paused = try decoder.pumpToMemberBoundary(source, sink, log.observer());
    try expectBoundary(&decoder, paused, firstCheckpoint(Decoder));
    try log.expectEvents(2);
    try t.expectEqual(writes, io.writes);
    try expectDone(&decoder, try decoder.pump(source, sink), members.len, plain.len);
    try t.expectEqualStrings(plain, output[0..io.write_pos]);
}

fn rejectBadFooter(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [first.len + last.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    for ([_]struct { offset_from_end: usize, err: Decoder.Error }{
        .{ .offset_from_end = 8, .err = error.ChecksumMismatch },
        .{ .offset_from_end = 4, .err = error.SizeMismatch },
    }) |case| {
        var damaged = (first ++ last).*;
        damaged[damaged.len - case.offset_from_end] ^= 1;
        var io = Io{ .input = &damaged, .output = &output };
        const source = io.source(scratch.len);
        const sink = io.sink();
        var decoder = try Decoder.init(options(Decoder), &history, &scratch);
        try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), firstCheckpoint(Decoder));
        try t.expectError(case.err, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expect(decoder.memberCheckpoint() == null);
        try t.expectEqualStrings(plain, output[0..io.write_pos]);
        const writes = io.writes;
        try t.expectError(case.err, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expectEqual(writes, io.writes);
    }
}

fn restoreValidation(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [4]u8 = undefined;
    const saved = firstCheckpoint(Decoder);
    var opts = options(Decoder);
    const Invalid = enum { zero_members, impossible_count, member_offset, member_output, input_read };
    for ([_]Invalid{ .zero_members, .impossible_count, .member_offset, .member_output, .input_read }) |case| {
        var invalid = saved;
        switch (case) {
            .zero_members => invalid.member_count = 0,
            .impossible_count => invalid.member_count = 2,
            .member_offset => invalid.member_offset = saved.input_read + 1,
            .member_output => invalid.member_output = saved.output_written + 1,
            .input_read => invalid.input_read = header.len,
        }
        opts.checkpoint = invalid;
        try t.expectError(error.InvalidStreamState, Decoder.init(opts, &history, &scratch));
    }

    opts.checkpoint = saved;
    opts.decode.allow_concatenated = false;
    try t.expectError(error.InvalidStreamState, Decoder.init(opts, &history, &scratch));
    opts.decode.allow_concatenated = true;
    opts.input_len = saved.input_read - 1;
    try t.expectError(error.TruncatedFrame, Decoder.init(opts, &history, &scratch));
    opts.input_len = null;
    var decoder = try Decoder.init(opts, &history, &scratch);
    var io = Io{ .input = first[0 .. first.len - 1], .output = &.{} };
    try t.expectError(error.TruncatedFrame, decoder.pumpToMemberBoundary(io.source(1), io.sink(), null));
    try t.expectEqual(@as(usize, 0), io.reads);
    try t.expectEqual(@as(usize, 0), io.writes);

    opts.decode.max_members = 0;
    try t.expectError(error.OutputLimitExceeded, Decoder.init(opts, &history, &scratch));
    opts.decode.max_members = 1;
    opts.decode.max_output_len = saved.output_written - 1;
    try t.expectError(error.OutputLimitExceeded, Decoder.init(opts, &history, &scratch));
    opts.decode.max_output_len = saved.output_written;
    opts.decode.expected_output_len = saved.output_written - 1;
    try t.expectError(error.SizeMismatch, Decoder.init(opts, &history, &scratch));
}

fn cumulativeLimits(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var output = [_]u8{ 'a', 'b', 'c', 0 };
    for ([_]enum { members, max_output, exact_output }{ .members, .max_output, .exact_output }) |limit| {
        var opts = options(Decoder);
        opts.checkpoint = firstCheckpoint(Decoder);
        switch (limit) {
            .members => opts.decode.max_members = 1,
            .max_output => opts.decode.max_output_len = 3,
            .exact_output => opts.decode.expected_output_len = 3,
        }
        var io = Io{ .input = members, .output = &output, .read_pos = first.len, .write_pos = 3 };
        const source = io.source(scratch.len);
        const sink = io.sink();
        var decoder = try Decoder.init(opts, &history, &scratch);
        if (limit != .members) {
            try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), .{
                .input_read = first.len + empty.len,
                .output_written = 3,
                .member_count = 2,
                .member_offset = first.len,
                .member_output = 0,
            });
        }
        const expected: Decoder.Error = if (limit == .exact_output) error.SizeMismatch else error.OutputLimitExceeded;
        try t.expectError(expected, decoder.pumpToMemberBoundary(source, sink, null));
        try t.expect(decoder.memberCheckpoint() == null);
        try t.expectEqual(@as(usize, 0), io.writes);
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
    var io = Io{
        .input = last,
        .output = &output,
        .input_prefix = saved.input_read,
        .output_prefix = saved.output_written,
    };
    const source = io.source(scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(opts, &history, &scratch);
    var log = HeaderLog{
        .io = &io,
        .member_index = saved.member_count,
        .member_offset = saved.input_read,
        .output_before_member = saved.output_written,
    };
    const boundary = try decoder.pumpToMemberBoundary(source, sink, log.observer());
    try expectBoundary(&decoder, boundary, .{
        .input_read = saved.input_read + last.len,
        .output_written = saved.output_written + 1,
        .member_count = saved.member_count + 1,
        .member_offset = saved.input_read,
        .member_output = 1,
    });
    try log.expectEvents(2);
    try t.expectEqualStrings("A", output[0..io.write_pos]);
    const complete = try decoder.pumpToMemberBoundary(source, sink, log.observer());
    try expectMemberDone(&decoder, complete, saved.input_read + last.len, saved.output_written + 1);
    try log.expectEvents(2);
}

fn trailingData(comptime Decoder: type) !void {
    const with_tail = first ++ "\x1f\xfftail";
    var history: [window_len]u8 = undefined;
    var scratch: [7]u8 = undefined;
    var output: [3]u8 = undefined;
    var opts = options(Decoder);
    opts.decode.allow_trailing_data = true;
    var io = Io{ .input = with_tail, .output = &output };
    const source = io.source(1);
    const sink = io.sink();
    var decoder = try Decoder.init(opts, &history, &scratch);
    const saved = try decoder.pumpToMemberBoundary(source, sink, null);
    try expectBoundary(&decoder, saved, firstCheckpoint(Decoder));
    try t.expectEqual(first.len, io.read_pos);

    opts.checkpoint = saved.member_boundary;
    decoder = try Decoder.init(opts, &history, &scratch);
    const complete = try decoder.pumpToMemberBoundary(source, sink, null);
    try expectMemberDone(&decoder, complete, first.len, output.len);
    try t.expectEqual(first.len + 2, io.read_pos);

    opts.checkpoint = null;
    opts.decode.allow_concatenated = false;
    io.read_pos = 0;
    io.write_pos = 0;
    decoder = try Decoder.init(opts, &history, &scratch);
    const single = try decoder.pumpToMemberBoundary(source, sink, null);
    try expectMemberDone(&decoder, single, first.len, output.len);
    try t.expectEqual(first.len, io.read_pos);
}

fn padding(comptime Decoder: type) !void {
    const padded = first ++ "\x00\x00\x00";
    var history: [window_len]u8 = undefined;
    var scratch: [padded.len]u8 = undefined;
    var output: [3]u8 = undefined;
    var opts = options(Decoder);
    opts.decode.allow_trailing_zero_padding = true;
    for ([_][]const u8{ padded, padded ++ last }) |wire| {
        var io = Io{ .input = wire, .output = &output };
        const source = io.source(1);
        const sink = io.sink();
        opts.checkpoint = null;
        var decoder = try Decoder.init(opts, &history, &scratch);
        const saved = try decoder.pumpToMemberBoundary(source, sink, null);
        try expectBoundary(&decoder, saved, firstCheckpoint(Decoder));
        try t.expectEqual(first.len, io.read_pos);
        opts.checkpoint = saved.member_boundary;
        decoder = try Decoder.init(opts, &history, &scratch);
        if (wire.len == padded.len) {
            const complete = try decoder.pumpToMemberBoundary(source, sink, null);
            try expectMemberDone(&decoder, complete, padded.len, output.len);
        } else {
            try t.expectError(error.TrailingData, decoder.pumpToMemberBoundary(source, sink, null));
            try t.expect(decoder.memberCheckpoint() == null);
        }
    }
}

fn autoZlib(comptime Decoder: type) !void {
    const wire = "\x78\x01" ++ fixtures.stored ++ "\x02\x4d\x01\x27" ++
        "\x78\x01" ++ fixtures.literal ++ "\x00\x42\x00\x42";
    var history: [window_len]u8 = undefined;
    var scratch: [7]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &output };
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    var log = HeaderLog{ .io = &io, .member_index = 0, .member_offset = 0, .output_before_member = 0 };
    const complete = try decoder.pumpToMemberBoundary(io.source(1), io.sink(), log.observer());
    try expectMemberDone(&decoder, complete, wire.len, plain.len);
    try t.expectEqualStrings(plain, output[0..io.write_pos]);
    try log.expectEvents(0);
}
