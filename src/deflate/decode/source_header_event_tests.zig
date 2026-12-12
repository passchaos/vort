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
const extra = "VX\x02\x00\x00\xff";
const filename = "a.txt";
const comment = "hi";
// RFC 1952 all-option header from the incremental event contracts.
const rich_header = "\x1f\x8b\x08\x1f\x04\x03\x02\x01\x02\x03" ++
    "\x06\x00" ++ extra ++ filename ++ "\x00" ++ comment ++ "\x00\xc3\xc9";
const rich = rich_header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00"; // abc
const plain_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const plain = plain_header ++ "\x73\x02\x00\x31\xcf\xd0\x4a\x01\x00\x00\x00"; // B
const members = rich ++ plain;
const first_output = "abc";
const member_output = first_output ++ "B";

const rich_events = [_]Header.Event{
    .{ .start = .{
        .member_index = 0,
        .member_offset = 0,
        .text = true,
        .mtime = 0x01020304,
        .extra_flags = 2,
        .os = 3,
        .has_extra = true,
        .has_filename = true,
        .has_comment = true,
        .has_header_crc = true,
    } },
    field(.extra, 0, extra),
    field(.filename, 0, filename),
    field(.comment, 0, comment),
    .{ .complete = .{ .member_index = 0, .header_end_offset = rich_header.len } },
};

const plain_events = [_]Header.Event{
    .{ .start = .{
        .member_index = 1,
        .member_offset = rich.len,
        .text = false,
        .mtime = 0,
        .extra_flags = 0,
        .os = 255,
        .has_extra = false,
        .has_filename = false,
        .has_comment = false,
        .has_header_crc = false,
    } },
    .{ .complete = .{ .member_index = 1, .header_end_offset = rich.len + plain_header.len } },
};

fn field(name: Header.Field, offset: usize, bytes: []const u8) Header.Event {
    return .{ .field = .{ .member_index = 0, .field = name, .offset = offset, .bytes = bytes } };
}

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

const Log = struct {
    io: *const Io,
    expected: []const Header.Event = &.{},
    next: usize = 0,
    field_read: usize = 0,
    failure: ?anyerror = null,

    fn observer(self: *Log) Header.Observer {
        return .{ .context = self, .on_event = receive };
    }

    fn receive(context: ?*anyopaque, event: Header.Event) void {
        const self: *Log = @ptrCast(@alignCast(context.?));
        if (self.failure == null) self.match(event) catch |err| {
            self.failure = err;
        };
    }

    // Validate borrowed bytes synchronously and allow any field chunk size.
    fn match(self: *Log, event: Header.Event) !void {
        try t.expect(self.next < self.expected.len);
        const expected = self.expected[self.next];
        try t.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(event));
        const member_index = switch (event) {
            inline else => |part| part.member_index,
        };
        const written: usize = if (member_index == 0) 0 else first_output.len;
        try t.expectEqual(written, self.io.write_pos);
        switch (event) {
            .start => |start| try t.expectEqual(expected.start, start),
            .field => |chunk| {
                try t.expectEqual(expected.field.member_index, chunk.member_index);
                try t.expectEqual(expected.field.field, chunk.field);
                try t.expectEqual(expected.field.offset + self.field_read, chunk.offset);
                const rest = expected.field.bytes[self.field_read..];
                try t.expect(chunk.bytes.len != 0 and chunk.bytes.len <= rest.len);
                try t.expectEqualSlices(u8, rest[0..chunk.bytes.len], chunk.bytes);
                self.field_read += chunk.bytes.len;
                if (self.field_read != expected.field.bytes.len) return;
                self.field_read = 0;
            },
            .complete => |complete| try t.expectEqual(expected.complete, complete),
        }
        self.next += 1;
    }

    fn done(self: *const Log) !void {
        if (self.failure) |err| return err;
        try t.expectEqual(self.expected.len, self.next);
        try t.expectEqual(@as(usize, 0), self.field_read);
    }
};

pub fn contracts(comptime D: type) !void {
    try t.expect(Header.Observer == D.GzipIncrementalDecoder.HeaderObserver);
    inline for (.{ D.GzipSourceDecoder, D.ZlibOrGzipSourceDecoder }) |Decoder| {
        try fragmented(Decoder);
        try rejected(Decoder);
        try sourceRetry(Decoder);
        try sinkRetry(Decoder);
        try ordinaryPump(Decoder);
    }
    try zlibDictionary(D);
}

fn options(comptime Decoder: type) Decoder.Options {
    return .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    };
}

fn expectComplete(decoder: anytype, result: anytype, io: *const Io, input_len: usize, decoded: []const u8) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .output_written = decoded.len,
        .next_input_offset = input_base + input_len,
        .next_output_offset = output_base + decoded.len,
    }, result);
    const state = decoder.snapshot();
    try t.expect(state.done);
    try t.expectEqual(@as(Count, decoded.len), state.output_written);
    try t.expectEqual(@as(usize, 0), state.pending_output);
    try t.expectEqualStrings(decoded, io.output[0..io.write_pos]);
}

fn fragmented(comptime Decoder: type) !void {
    const wire = members ++ plain;
    const events = rich_events ++ plain_events;
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: [member_output.len]u8 = undefined;
    var bounded = options(Decoder);
    bounded.input_len = members.len;
    for ([_]usize{ 1, 7 }) |quantum| {
        var io = Io{ .input = wire, .readable_end = members.len, .output = &decoded };
        var decoder = try Decoder.init(bounded, &history, &scratch);
        var log = Log{ .io = &io, .expected = &events };
        const source = io.source(quantum);
        const sink = io.sink();
        const result = try decoder.pumpWithHeaderEvents(source, sink, log.observer());
        try log.done();
        try expectComplete(&decoder, result, &io, members.len, member_output);
        try t.expectEqual(members.len, io.read_pos);

        const reads = io.reads;
        const writes = io.writes;
        var silent = Log{ .io = &io };
        try t.expectEqual(result, try decoder.pumpWithHeaderEvents(source, sink, silent.observer()));
        try silent.done();
        try t.expectEqual(reads, io.reads);
        try t.expectEqual(writes, io.writes);
    }
}

fn rejected(comptime Decoder: type) !void {
    var bad_crc = rich.*;
    bad_crc[rich_header.len - 1] ^= 1;
    const cases = [_]struct {
        wire: []const u8,
        err: Decoder.Error,
        input_read: Count,
        events: usize,
    }{
        .{ .wire = &bad_crc, .err = error.BadGzipHeader, .input_read = rich_header.len, .events = 4 },
        .{ .wire = rich[0 .. rich_header.len - 1], .err = error.TruncatedFrame, .input_read = rich_header.len - 1, .events = 4 },
        .{ .wire = rich, .err = error.OutputLimitExceeded, .input_read = 12, .events = 1 },
    };
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    for (cases) |case| {
        var limits = options(Decoder);
        if (case.err == error.OutputLimitExceeded) {
            if (@hasField(@TypeOf(limits.decode), "max_header_metadata_len")) {
                limits.decode.max_header_metadata_len = 5;
            } else {
                limits.decode.max_gzip_header_metadata_len = 5;
            }
        }
        var io = Io{ .input = case.wire, .output = &.{} };
        var decoder = try Decoder.init(limits, &history, &scratch);
        var log = Log{ .io = &io, .expected = rich_events[0..case.events] };
        const source = io.source(1);
        const sink = io.sink();
        try t.expectError(case.err, decoder.pumpWithHeaderEvents(source, sink, log.observer()));
        try log.done();
        const failed = decoder.snapshot();
        try t.expect(!failed.done);
        try t.expectEqual(case.input_read, failed.input_read);
        try t.expectEqual(@as(usize, 0), io.writes);
        const reads = io.reads;
        var silent = Log{ .io = &io };
        try t.expectError(case.err, decoder.pumpWithHeaderEvents(source, sink, silent.observer()));
        try silent.done();
        try t.expectEqual(failed, decoder.snapshot());
        try t.expectEqual(reads, io.reads);
        try t.expectEqual(@as(usize, 0), io.writes);
    }
}

fn sourceRetry(comptime Decoder: type) !void {
    const split = rich_header.len - 1;
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: [first_output.len]u8 = undefined;
    var io = Io{ .input = rich, .output = &decoded, .fail_read_at = split };
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    const source = io.source(7);
    const sink = io.sink();

    var before = Log{ .io = &io, .expected = rich_events[0 .. rich_events.len - 1] };
    try t.expectError(error.SourceReadFailed, decoder.pumpWithHeaderEvents(source, sink, before.observer()));
    try before.done();
    try t.expectEqual(@as(Count, split), decoder.snapshot().input_read);
    try t.expectEqual(@as(usize, 0), io.writes);

    var after = Log{ .io = &io, .expected = rich_events[rich_events.len - 1 ..] };
    const result = try decoder.pumpWithHeaderEvents(source, sink, after.observer());
    try after.done();
    try before.done();
    try expectComplete(&decoder, result, &io, rich.len, first_output);
}

fn sinkRetry(comptime Decoder: type) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [members.len]u8 = undefined;
    var decoded: [member_output.len]u8 = undefined;
    var io = Io{ .input = members, .output = &decoded, .fail_write_at = 1 };
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    const source = io.source(scratch.len);
    const sink = io.sink();

    var before = Log{ .io = &io, .expected = &rich_events };
    try t.expectError(error.SinkWriteFailed, decoder.pumpWithHeaderEvents(source, sink, before.observer()));
    try before.done();
    const paused = decoder.snapshot();
    try t.expectEqual(@as(Count, 1), paused.output_written);
    try t.expect(paused.pending_output != 0);
    try t.expectEqual(members.len, io.read_pos);

    // The complete next header is already buffered when draining fails again.
    io.fail_write_at = io.write_pos;
    var blocked = Log{ .io = &io };
    try t.expectError(error.SinkWriteFailed, decoder.pumpWithHeaderEvents(source, sink, blocked.observer()));
    try blocked.done();
    try t.expectEqual(paused, decoder.snapshot());

    var after = Log{ .io = &io, .expected = &plain_events };
    const result = try decoder.pumpWithHeaderEvents(source, sink, after.observer());
    try after.done();
    try before.done();
    try blocked.done();
    try expectComplete(&decoder, result, &io, members.len, member_output);
}

fn ordinaryPump(comptime Decoder: type) !void {
    const skipped = 2;
    const split = 10 + 2 + extra.len + skipped;
    const remaining = [_]Header.Event{ field(.filename, skipped, filename[skipped..]), rich_events[3], rich_events[4] } ++ plain_events;
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: [member_output.len]u8 = undefined;
    var io = Io{ .input = members, .output = &decoded, .fail_read_at = split };
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    const source = io.source(scratch.len);
    const sink = io.sink();
    try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
    try t.expectEqual(@as(Count, split), decoder.snapshot().input_read);
    var log = Log{ .io = &io, .expected = &remaining };
    const result = try decoder.pumpWithHeaderEvents(source, sink, log.observer());
    try log.done();
    try expectComplete(&decoder, result, &io, members.len, member_output);
}

fn zlibDictionary(comptime D: type) !void {
    const Decoder = D.ZlibOrGzipSourceDecoder;
    const zlib_literal = "\x78\x01" ++ fixtures.literal ++ "\x00\x42\x00\x42";
    const dictionary_frame = comptime fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);
    const zlib_members = zlib_literal ++ dictionary_frame.bytes[0..dictionary_frame.len];
    const wire = zlib_members ++ rich;
    const expected = "A" ++ fixtures.dictionary;
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [expected.len]u8 = undefined;
    var io = Io{ .input = wire, .output = &decoded };
    var decoder = try Decoder.init(options(Decoder), &history, &scratch);
    const sink = io.sink();
    var log = Log{ .io = &io };
    const source = io.source(1);
    try t.expectError(error.NeedDictionary, decoder.pumpWithHeaderEvents(source, sink, log.observer()));
    try log.done();
    try t.expectEqual(@as(?D.ZlibOrGzipFormat, .zlib), decoder.decodeSnapshot().format);
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    try t.expectEqualStrings("A", decoded[0..io.write_pos]);
    const paused = decoder.snapshot();
    const reads = io.reads;
    const writes = io.writes;
    try t.expectError(error.NeedDictionary, decoder.pumpWithHeaderEvents(source, sink, log.observer()));
    try log.done();
    try t.expectEqual(paused, decoder.snapshot());
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);

    try decoder.provideDictionary(fixtures.dictionary);
    const result = try decoder.pumpWithHeaderEvents(source, sink, log.observer());
    try log.done();
    try expectComplete(&decoder, result, &io, zlib_members.len, expected);
}
