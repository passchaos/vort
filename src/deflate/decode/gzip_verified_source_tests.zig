const std = @import("std");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Header = @import("../incremental/decoder/gzip_header_events.zig");
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");
const t = std.testing;

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const history_len = 32 * 1024;
const sentinel: u8 = 0xa5;
const header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const first_plain = "abc";
const second_plain = "second member";
const first = header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00";
const second = header ++ "\x01\x0d\x00\xf2\xff" ++ second_plain ++ footer(second_plain);
const empty = header ++ fixtures.empty_raw ++ "\x00" ** 8;
const members = first ++ second;
const plain = first_plain ++ second_plain;

fn footer(comptime bytes: []const u8) [8]u8 {
    var result: [8]u8 = undefined;
    std.mem.writeInt(u32, result[0..4], std.hash.Crc32.hash(bytes), .little);
    std.mem.writeInt(u32, result[4..8], bytes.len, .little);
    return result;
}

const Io = struct {
    input: []const u8,
    output: []u8,
    input_prefix: u64 = 0,
    output_prefix: u64 = 0,
    read_pos: usize = 0,
    write_pos: usize = 0,
    read_stop: ?usize = null,
    write_stop: ?usize = null,
    reads: usize = 0,
    writes: usize = 0,

    fn source(self: *Io, quantum: usize) Source {
        return .{
            .context = self,
            .len = input_base + self.input_prefix + self.input.len,
            .read_at = readAt,
            .max_read_size = quantum,
        };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 4 };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        const end = self.read_stop orelse self.input.len;
        if (offset != input_base + self.input_prefix + self.read_pos or
            self.read_pos >= end or dest.len == 0 or dest.len > self.input.len - self.read_pos)
            return error.SourceReadFailed;
        const amount = @min(dest.len, end - self.read_pos, 2);
        @memcpy(dest[0..amount], self.input[self.read_pos..][0..amount]);
        self.read_pos += amount;
        return amount;
    }

    fn writeAt(raw: *anyopaque, offset: u64, data: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        const end = self.write_stop orelse self.output.len;
        if (offset != output_base + self.output_prefix + self.write_pos or
            self.write_pos >= end or data.len == 0 or data.len > 4 or data.len > self.output.len - self.write_pos)
            return error.SinkWriteFailed;
        const amount = @min(data.len, end - self.write_pos, 2);
        @memcpy(self.output[self.write_pos..][0..amount], data[0..amount]);
        self.write_pos += amount;
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

const HeaderLog = struct {
    starts: usize = 0,
    completes: usize = 0,
    fields: usize = 0,
    member_index: u64 = 0,
    member_offset: u64 = 0,
    header_end_offset: u64 = 0,

    fn observer(self: *HeaderLog) Header.Observer {
        return .{ .context = self, .on_event = receive };
    }

    fn receive(raw: ?*anyopaque, event: Header.Event) void {
        const self: *HeaderLog = @ptrCast(@alignCast(raw.?));
        switch (event) {
            .start => |start| {
                self.starts += 1;
                self.member_index = start.member_index;
                self.member_offset = start.member_offset;
            },
            .complete => |complete| {
                self.completes += 1;
                self.header_end_offset = complete.header_end_offset;
            },
            .field => self.fields += 1,
        }
    }

    fn expectHeader(self: *const HeaderLog, index: u64, offset: u64) !void {
        try t.expectEqual(HeaderLog{
            .starts = 1,
            .completes = 1,
            .member_index = index,
            .member_offset = offset,
            .header_end_offset = offset + header.len,
        }, self.*);
    }
};

pub fn contracts(comptime D: type) !void {
    try invalidStorageAndOptions(D);
    try rejectedMembers(D);
    try sourceAndSinkRetries(D);
    try scratchGrowth(D);
    try singleAndEmptyMembers(D);
    try wideCheckpoint(D);
}

fn options(comptime D: type) D.GzipSourceDecoder.Options {
    return .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true },
    };
}

fn firstCheckpoint(comptime D: type) D.GzipSourceMemberCheckpoint {
    return .{
        .input_read = first.len,
        .output_written = first_plain.len,
        .member_count = 1,
        .member_offset = 0,
        .member_output = first_plain.len,
    };
}

fn expectBoundary(decoder: anytype, result: anytype, expected: @TypeOf(result.member_boundary)) !void {
    try t.expectEqual(@as(@TypeOf(result), .{ .member_boundary = expected }), result);
    try t.expectEqual(@as(?@TypeOf(expected), expected), decoder.checkpoint());
    const state = decoder.snapshot();
    try t.expect(!state.done);
    try t.expectEqual(expected.input_read, state.input_read);
    try t.expectEqual(expected.output_written, state.decoded_output);
    try t.expectEqual(expected.output_written, state.output_written);
    try t.expectEqual(expected.output_written, state.complete_output_written);
    try t.expectEqual(@as(usize, 0), state.staged_output);
    try t.expectEqual(@as(usize, 0), state.pending_output);
}

fn expectDone(decoder: anytype, result: anytype, input_read: u64, output_written: u64) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = input_read,
        .output_written = output_written,
        .next_input_offset = input_base + input_read,
        .next_output_offset = output_base + output_written,
    }, result);
    const state = decoder.snapshot();
    try t.expect(state.done);
    try t.expectEqual(input_read, state.input_read);
    try t.expectEqual(output_written, state.decoded_output);
    try t.expectEqual(output_written, state.output_written);
    try t.expectEqual(output_written, state.complete_output_written);
    try t.expectEqual(@as(usize, 0), state.staged_output);
    try t.expectEqual(@as(usize, 0), state.pending_output);
}

fn invalidStorageAndOptions(comptime D: type) !void {
    const Decoder = D.GzipVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [8]u8 = undefined;
    var member_scratch: [8]u8 = undefined;
    var opts = options(D);

    opts.decode.ignore_crc32 = true;
    try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, &member_scratch));
    opts.decode.ignore_crc32 = false;
    opts.decode.ignore_isize = true;
    try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, &member_scratch));
    opts.decode.ignore_isize = false;
    try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, history[1..8]));
    try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, input_scratch[1..]));
}

fn rejectedMembers(comptime D: type) !void {
    const Decoder = D.GzipVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [17]u8 = undefined;
    var member_scratch: [second_plain.len]u8 = undefined;
    const expected_checkpoint = firstCheckpoint(D);

    for ([_]struct { failure: Decoder.Error, corrupt_at: ?usize = null, truncate: usize = 0 }{
        .{ .failure = error.ChecksumMismatch, .corrupt_at = members.len - 8 },
        .{ .failure = error.SizeMismatch, .corrupt_at = members.len - 4 },
        .{ .failure = error.TruncatedFrame, .truncate = 1 },
    }) |case| {
        var damaged = members.*;
        if (case.corrupt_at) |offset| damaged[offset] ^= 1;
        var output: [plain.len]u8 = @splat(sentinel);
        var io = Io{ .input = damaged[0 .. damaged.len - case.truncate], .output = &output };
        const source = io.source(input_scratch.len);
        const sink = io.sink();
        var decoder = try Decoder.init(options(D), &history, &input_scratch, &member_scratch);
        try t.expect(decoder.checkpoint() == null);
        try t.expectError(case.failure, decoder.pump(source, sink));
        try t.expectEqual(@as(?D.GzipSourceMemberCheckpoint, expected_checkpoint), decoder.checkpoint());
        const state = decoder.snapshot();
        try t.expectEqual(@as(u64, first_plain.len), state.output_written);
        try t.expectEqual(@as(u64, first_plain.len), state.complete_output_written);
        try t.expectEqual(@as(usize, 0), state.pending_output);
        try t.expectEqual(first_plain.len, io.write_pos);
        try t.expectEqualStrings(first_plain, output[0..io.write_pos]);
        try t.expect(std.mem.allEqual(u8, output[io.write_pos..], sentinel));

        const writes = io.writes;
        try t.expectError(case.failure, decoder.pump(source, sink));
        try t.expectEqual(writes, io.writes);
    }
}

fn sourceAndSinkRetries(comptime D: type) !void {
    const Decoder = D.GzipVerifiedSourceDecoder;
    const prior = firstCheckpoint(D);
    var history: [history_len]u8 = undefined;
    var input_scratch: [7]u8 = undefined;
    var member_scratch: [second_plain.len]u8 = undefined;
    var output: [plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = members, .output = &output, .read_stop = members.len - 1 };
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(options(D), &history, &input_scratch, &member_scratch);
    try expectBoundary(&decoder, try decoder.pumpToMemberBoundary(source, sink, null), prior);
    const first_writes = io.writes;
    var log: HeaderLog = .{};

    try t.expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(source, sink, log.observer()));
    try log.expectHeader(1, first.len);
    const staged = decoder.snapshot();
    try t.expectEqual(@as(u64, members.len - 1), staged.input_read);
    try t.expectEqual(@as(u64, plain.len), staged.decoded_output);
    try t.expectEqual(@as(u64, first_plain.len), staged.output_written);
    try t.expectEqual(@as(u64, first_plain.len), staged.complete_output_written);
    try t.expectEqual(second_plain.len, staged.staged_output);
    try t.expectEqual(@as(usize, 0), staged.pending_output);
    try t.expectEqual(first_writes, io.writes);
    try t.expectEqual(@as(?D.GzipSourceMemberCheckpoint, prior), decoder.checkpoint());

    io.read_stop = null;
    io.write_stop = first_plain.len + 2;
    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, log.observer()));
    const pending = decoder.snapshot();
    try t.expectEqual(@as(u64, members.len), pending.input_read);
    try t.expectEqual(@as(u64, plain.len), pending.decoded_output);
    try t.expectEqual(@as(u64, first_plain.len + 2), pending.output_written);
    try t.expectEqual(@as(u64, first_plain.len), pending.complete_output_written);
    try t.expectEqual(second_plain.len - 2, pending.pending_output);
    try t.expectEqualStrings(plain[0 .. first_plain.len + 2], output[0..io.write_pos]);
    try t.expect(std.mem.allEqual(u8, output[io.write_pos..], sentinel));
    try t.expectEqual(@as(?D.GzipSourceMemberCheckpoint, prior), decoder.checkpoint());

    const verified_reads = io.reads;
    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, log.observer()));
    try t.expectEqual(verified_reads, io.reads);
    io.write_stop = null;
    const second_boundary = try decoder.pumpToMemberBoundary(source, sink, log.observer());
    try expectBoundary(&decoder, second_boundary, .{
        .input_read = members.len,
        .output_written = plain.len,
        .member_count = 2,
        .member_offset = first.len,
        .member_output = second_plain.len,
    });
    try log.expectHeader(1, first.len);
    try t.expectEqual(verified_reads, io.reads);
    try t.expectEqualStrings(plain, &output);
    try expectDone(&decoder, try decoder.pump(source, sink), members.len, plain.len);

    // Restore the first verified boundary and replay just the second member.
    var opts = options(D);
    opts.checkpoint = prior;
    opts.decode.expected_output_len = plain.len;
    var restored = try Decoder.init(opts, &history, &input_scratch, &member_scratch);
    try t.expectEqual(@as(?D.GzipSourceMemberCheckpoint, prior), restored.checkpoint());
    io.read_pos = first.len;
    io.write_pos = first_plain.len;
    @memset(output[first_plain.len..], sentinel);
    try expectDone(&restored, try restored.pump(source, sink), members.len, plain.len);
    try t.expectEqualStrings(plain, &output);
}

fn scratchGrowth(comptime D: type) !void {
    const Decoder = D.GzipVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [7]u8 = undefined;
    var small: [2]u8 = undefined;
    var larger: [second_plain.len]u8 = undefined;
    var output: [second_plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = second, .output = &output };
    const source = io.source(1);
    const sink = io.sink();
    var decoder = try Decoder.init(options(D), &history, &input_scratch, &small);

    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    const blocked = decoder.snapshot();
    const required = blocked.required_member_scratch_len orelse return error.MissingScratchRequirement;
    try t.expect(required > small.len and required <= larger.len);
    try t.expectEqual(small.len, blocked.staged_output);
    try t.expectEqual(@as(usize, 0), blocked.pending_output);
    try t.expectEqualStrings(second_plain[0..small.len], &small);
    try t.expectEqual(@as(usize, 0), io.writes);
    try t.expect(std.mem.allEqual(u8, &output, sentinel));
    try t.expect(decoder.checkpoint() == null);

    const blocked_reads = io.reads;
    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    try t.expectEqual(blocked_reads, io.reads);
    try t.expectError(error.InvalidBlockPlan, decoder.replaceMemberScratch(&history));
    try t.expectError(error.InvalidBlockPlan, decoder.replaceMemberScratch(&input_scratch));
    try t.expectEqual(@as(?u64, required), decoder.snapshot().required_member_scratch_len);

    try decoder.replaceMemberScratch(&larger);
    @memset(&small, sentinel);
    try expectDone(&decoder, try decoder.pump(source, sink), second.len, second_plain.len);
    try t.expectEqual(@as(?u64, null), decoder.snapshot().required_member_scratch_len);
    try t.expectEqualStrings(second_plain, &output);
}

fn singleAndEmptyMembers(comptime D: type) !void {
    const Decoder = D.GzipVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [7]u8 = undefined;
    var member_scratch: [first_plain.len]u8 = undefined;
    var output: [first_plain.len]u8 = undefined;
    var opts = options(D);
    opts.decode = .{ .allow_trailing_data = true };
    var io = Io{ .input = members, .output = &output };
    var single = try Decoder.init(opts, &history, &input_scratch, &member_scratch);
    const single_result = try single.pumpToMemberBoundary(io.source(1), io.sink(), null);
    try t.expect(single_result == .done);
    try expectDone(&single, single_result.done, first.len, first_plain.len);
    try t.expectEqual(first.len, io.read_pos);
    try t.expectEqualStrings(first_plain, &output);

    io = .{ .input = empty, .output = &.{} };
    var empty_decoder = try Decoder.init(options(D), &history, &input_scratch, &.{});
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    try expectBoundary(&empty_decoder, try empty_decoder.pumpToMemberBoundary(source, sink, null), .{
        .input_read = empty.len,
        .output_written = 0,
        .member_count = 1,
        .member_offset = 0,
        .member_output = 0,
    });
    try expectDone(&empty_decoder, try empty_decoder.pump(source, sink), empty.len, 0);
    try t.expectEqual(@as(usize, 0), io.writes);
}

fn wideCheckpoint(comptime D: type) !void {
    const saved_input: u64 = (1 << 38) + 7;
    const Decoder = D.GzipVerifiedSourceDecoder;
    const prior: D.GzipSourceMemberCheckpoint = .{
        .input_read = saved_input,
        .output_written = (1 << 35) + 11,
        .member_count = (1 << 32) + 1,
        .member_offset = saved_input - first.len,
        .member_output = first_plain.len,
    };
    var history: [history_len]u8 = undefined;
    var input_scratch: [7]u8 = undefined;
    var member_scratch: [second_plain.len]u8 = undefined;
    var output: [second_plain.len]u8 = undefined;
    var opts = options(D);
    opts.checkpoint = prior;
    opts.input_len = prior.input_read + second.len;
    opts.decode.expected_output_len = prior.output_written + second_plain.len;
    var io = Io{
        .input = second,
        .output = &output,
        .input_prefix = prior.input_read,
        .output_prefix = prior.output_written,
    };
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    var decoder = try Decoder.init(opts, &history, &input_scratch, &member_scratch);
    var log: HeaderLog = .{};
    const next = try decoder.pumpToMemberBoundary(source, sink, log.observer());
    try expectBoundary(&decoder, next, .{
        .input_read = prior.input_read + second.len,
        .output_written = prior.output_written + second_plain.len,
        .member_count = prior.member_count + 1,
        .member_offset = prior.input_read,
        .member_output = second_plain.len,
    });
    try log.expectHeader(prior.member_count, prior.input_read);
    try expectDone(&decoder, try decoder.pump(source, sink), opts.input_len.?, opts.decode.expected_output_len.?);
    try t.expectEqualStrings(second_plain, &output);
}
