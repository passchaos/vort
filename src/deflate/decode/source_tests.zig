const std = @import("std");
const t = std.testing;
const Count = @import("../../core.zig").StreamCount;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const raw_window_len = 32 * 1024;
const stored_plain = "abc";

const Fault = struct {
    position: usize,
    mode: Mode,

    const Mode = enum { fail, zero, excessive };
};

const SparseInput = struct {
    bytes: []const u8,
    allowed_end: ?usize = null,
    max_chunk: usize = std.math.maxInt(usize),
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_requested: usize = 0,

    fn source(self: *SparseInput, max_read_size: usize) Source {
        return .{
            .context = self,
            .len = input_base + self.bytes.len,
            .read_at = readAt,
            .max_read_size = max_read_size,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *SparseInput = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.max_requested = @max(self.max_requested, output.len);
        const end = self.allowed_end orelse self.bytes.len;
        if (offset != input_base + self.position or output.len == 0 or
            self.position > end or output.len > end - self.position)
            return error.SourceReadFailed;

        var amount = @min(output.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.position) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SourceReadFailed,
                    .zero => 0,
                    .excessive => output.len + 1,
                };
            }
            amount = @min(amount, fault.position - self.position);
        }
        @memcpy(output[0..amount], self.bytes[self.position..][0..amount]);
        self.position += amount;
        return amount;
    }
};

const SparseOutput = struct {
    bytes: []u8,
    base: u64 = output_base,
    max_chunk: usize = std.math.maxInt(usize),
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_requested: usize = 0,
    committed_len: ?u64 = null,

    fn sink(self: *SparseOutput, max_write_size: usize) Sink {
        return .{
            .context = self,
            .write_at = writeAt,
            .set_len = setLen,
            .max_write_size = max_write_size,
        };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *SparseOutput = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.max_requested = @max(self.max_requested, input.len);
        if (offset != self.base + self.position or input.len == 0 or
            input.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;

        var amount = @min(input.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.position) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SinkWriteFailed,
                    .zero => 0,
                    .excessive => input.len + 1,
                };
            }
            amount = @min(amount, fault.position - self.position);
        }
        @memcpy(self.bytes[self.position..][0..amount], input[0..amount]);
        self.position += amount;
        return amount;
    }

    fn setLen(raw: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *SparseOutput = @ptrCast(@alignCast(raw));
        self.committed_len = length;
    }
};

pub fn contracts(comptime D: type) !void {
    const Decoder = D.RawDeflateSourceDecoder;
    try dynamicQuanta(Decoder);
    try trailingInput(Decoder);
    try sourceRetries(Decoder);
    try sinkRetries(Decoder);
    try codecFailures(Decoder);
    try admission(Decoder);
    try dictionaryHistory(Decoder);
    try deflate64History(@import("../../deflate64.zig").SourceDecoder);
}

fn expectResult(result: anytype, input_offset: u64, input_len: usize, output_offset: u64, output_len: usize) !void {
    comptime {
        if (@TypeOf(result.input_read) != Count or @TypeOf(result.output_written) != Count)
            @compileError("source results must use stream counters");
        if (@TypeOf(result.next_input_offset) != u64 or @TypeOf(result.next_output_offset) != u64)
            @compileError("source result offsets must be u64");
    }
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .output_written = output_len,
        .next_input_offset = input_offset + input_len,
        .next_output_offset = output_offset + output_len,
    }, result);
}

fn dynamicQuanta(comptime Decoder: type) !void {
    // Raw dynamic Huffman from zlib 1.2.11. Output wraps a 32 KiB history ring.
    const plain = "sparse callback contract: abcdefghijklmnopqrstuvwxyz\n" ** 650;
    const hex = "edcbc90182301000c0bf55a40ebb092b1e1001937860f536e173e63f6dcbb58d297229438e39c5baf49aa31f531ee234" ++
        "9e2fd7db3497fbb26e8fdafaf3f5feecdf43932449922449922449922449922449922449922449922449922449922449" ++
        "922449922449922449922449922449922449922449922449922449922449922449922449922449922449922449922449" ++
        "92244992244992244992244992244992244992244992fe9f7e";
    var wire: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&wire, hex);
    var history: [raw_window_len]u8 = undefined;
    var scratch: [64]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;
    const quanta = [_]struct { scratch: usize, read: usize, short_read: usize, write: usize, short_write: usize }{
        .{ .scratch = 1, .read = 3, .short_read = 3, .write = 79, .short_write = 29 },
        .{ .scratch = 23, .read = 11, .short_read = 3, .write = 97, .short_write = 43 },
        .{ .scratch = 64, .read = 64, .short_read = 64, .write = 101, .short_write = 101 },
    };
    for (quanta) |quantum| {
        var input = SparseInput{ .bytes = &wire, .max_chunk = quantum.short_read };
        var output = SparseOutput{ .bytes = &decoded, .max_chunk = quantum.short_write };
        var decoder = try Decoder.init(.{
            .input_offset = input_base,
            .output_offset = output_base,
            .expected_output_len = plain.len,
            .max_output_len = plain.len,
        }, &history, scratch[0..quantum.scratch]);
        const result = try decoder.pump(input.source(quantum.read), output.sink(quantum.write));
        try expectResult(result, input_base, wire.len, output_base, plain.len);
        try t.expectEqualSlices(u8, plain, &decoded);
        try t.expectEqual(wire.len, input.position);
        try t.expectEqual(plain.len, output.position);
        try t.expect(input.max_requested <= @min(quantum.scratch, quantum.read));
        try t.expect(output.max_requested <= quantum.write);
        const complete = decoder.snapshot();
        try t.expect(complete.done);
        try t.expectEqual(result.input_read, complete.input_read);
        try t.expectEqual(result.output_written, complete.decoded_output);
        try t.expectEqual(result.output_written, complete.output_written);
        try t.expectEqual(@as(usize, 0), complete.pending_output);
        try t.expectEqual(@as(?u64, null), output.committed_len);
    }
}

fn trailingInput(comptime Decoder: type) !void {
    const first_wire = fixtures.literal;
    const second_wire = fixtures.stored;
    const wire = first_wire ++ second_wire;
    var history: [raw_window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [1 + stored_plain.len]u8 = undefined;
    for ([_]bool{ false, true }) |bounded| {
        var input = SparseInput{ .bytes = &wire, .allowed_end = if (bounded) first_wire.len else null };
        var output = SparseOutput{ .bytes = &decoded, .max_chunk = 1 };
        const source = input.source(wire.len);
        const sink = output.sink(2);
        var first = try Decoder.init(.{
            .input_offset = input_base,
            .input_len = if (bounded) first_wire.len else null,
            .output_offset = output_base,
            .max_distance = 0,
        }, &history, &scratch);
        const result = try first.pump(source, sink);
        try expectResult(result, input_base, first_wire.len, output_base, 1);
        try t.expectEqual(@as(usize, if (bounded) first_wire.len else wire.len), input.position);
        const state = first.snapshot();
        try t.expect(state.done);
        try t.expectEqual(@as(Count, input.position), state.input_read + @as(Count, state.buffered_input));
        const read_calls = input.calls;
        const write_calls = output.calls;
        try t.expectEqual(result, try first.pump(source, sink));
        try t.expectEqual(read_calls, input.calls);
        try t.expectEqual(write_calls, output.calls);

        // A fresh decoder can start at the exact boundary even after prefetch.
        input.position = first_wire.len;
        input.allowed_end = null;
        var second = try Decoder.init(.{
            .input_offset = result.next_input_offset,
            .output_offset = result.next_output_offset,
        }, &history, &scratch);
        const next = try second.pump(source, sink);
        try expectResult(next, result.next_input_offset, second_wire.len, result.next_output_offset, stored_plain.len);
        try t.expectEqualSlices(u8, "A" ++ stored_plain, &decoded);
        try t.expectEqual(@as(?u64, null), output.committed_len);
        try sink.finish(next.next_output_offset);
        try t.expectEqual(@as(?u64, output_base + decoded.len), output.committed_len);
    }
}

fn sourceRetries(comptime Decoder: type) !void {
    var history: [raw_window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: [stored_plain.len]u8 = undefined;
    for ([_]Fault.Mode{ .fail, .excessive }) |mode| {
        const fault_position: usize = if (mode == .fail) 4 else 7;
        const prefix_len = fault_position -| 5;
        var input = SparseInput{
            .bytes = &fixtures.stored,
            .max_chunk = 2,
            .fault = .{ .position = fault_position, .mode = mode },
        };
        var output = SparseOutput{ .bytes = &decoded };
        const source = input.source(5);
        const sink = output.sink(2);
        var decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);
        try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
        const paused = decoder.snapshot();
        try t.expect(input.fault == null);
        try t.expectEqual(fault_position, input.position);
        try t.expectEqual(@as(Count, input.position), paused.input_read + @as(Count, paused.buffered_input));
        try t.expectEqual(@as(Count, prefix_len), paused.output_written);
        try t.expectEqualSlices(u8, stored_plain[0..prefix_len], decoded[0..prefix_len]);
        try t.expect(!paused.done);

        const resumed = try decoder.pump(source, sink);
        try expectResult(resumed, input_base, fixtures.stored.len, output_base, stored_plain.len);
        try t.expectEqualSlices(u8, stored_plain, &decoded);
    }
}

fn sinkRetries(comptime Decoder: type) !void {
    const wire = fixtures.stored ++ fixtures.literal;
    var history: [raw_window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [stored_plain.len]u8 = undefined;
    for ([_]Fault.Mode{ .fail, .zero, .excessive }) |mode| {
        var input = SparseInput{ .bytes = &wire };
        var output = SparseOutput{ .bytes = &decoded, .fault = .{ .position = 1, .mode = mode } };
        const source = input.source(scratch.len);
        const sink = output.sink(2);
        var decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);
        try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
        const paused = decoder.snapshot();
        try t.expect(output.fault == null);
        try t.expectEqual(wire.len, input.position);
        try t.expectEqual(@as(Count, input.position), paused.input_read + @as(Count, paused.buffered_input));
        try t.expectEqual(@as(usize, 1), output.position);
        try t.expectEqual(@as(Count, 1), paused.output_written);
        try t.expect(paused.pending_output != 0);
        try t.expectEqual(paused.decoded_output, paused.output_written + @as(Count, paused.pending_output));
        try t.expect(!paused.done);
        try t.expectEqualSlices(u8, stored_plain[0..1], decoded[0..1]);

        const resumed = try decoder.pump(source, sink);
        try expectResult(resumed, input_base, fixtures.stored.len, output_base, stored_plain.len);
        try t.expectEqualSlices(u8, stored_plain, &decoded);
        try t.expectEqual(@as(?u64, null), output.committed_len);
    }
}

fn codecFailures(comptime Decoder: type) !void {
    const base_options = Decoder.Options{ .input_offset = input_base, .output_offset = output_base };
    const cases = [_]struct {
        wire: []const u8,
        options: Decoder.Options,
        allowed_end: ?usize = null,
        fault: ?Fault = null,
        err: Decoder.Error,
    }{
        .{ .wire = &.{7}, .options = base_options, .err = error.InvalidDeflateBlockType },
        .{ .wire = fixtures.stored[0 .. fixtures.stored.len - 1], .options = base_options, .err = error.TruncatedFrame },
        .{
            .wire = &fixtures.stored,
            .options = .{ .input_offset = input_base, .output_offset = output_base, .input_len = fixtures.stored.len - 1 },
            .allowed_end = fixtures.stored.len - 1,
            .err = error.TruncatedFrame,
        },
        .{ .wire = &fixtures.stored, .options = base_options, .fault = .{ .position = 5, .mode = .zero }, .err = error.TruncatedFrame },
        .{ .wire = &fixtures.stored, .options = .{ .input_offset = input_base, .output_offset = output_base, .max_output_len = 2 }, .err = error.OutputLimitExceeded },
        .{ .wire = &fixtures.stored, .options = .{ .input_offset = input_base, .output_offset = output_base, .expected_output_len = 4 }, .err = error.SizeMismatch },
    };
    var history: [raw_window_len]u8 = undefined;
    var scratch: [3]u8 = undefined;
    var decoded: [stored_plain.len]u8 = undefined;
    for (cases) |case| {
        var input = SparseInput{ .bytes = case.wire, .allowed_end = case.allowed_end, .fault = case.fault };
        var output = SparseOutput{ .bytes = &decoded };
        const source = input.source(scratch.len);
        const sink = output.sink(2);
        var decoder = try Decoder.init(case.options, &history, &scratch);
        try t.expectError(case.err, decoder.pump(source, sink));
        try t.expect(input.fault == null);
        const paused = decoder.snapshot();
        try t.expectEqual(@as(Count, input.position), paused.input_read + @as(Count, paused.buffered_input));
        const read_calls = input.calls;
        const write_calls = output.calls;
        try t.expect(!paused.done);
        try t.expectError(case.err, decoder.pump(source, sink));
        try t.expectEqual(paused, decoder.snapshot());
        try t.expectEqual(read_calls, input.calls);
        try t.expectEqual(write_calls, output.calls);
    }
}

fn admission(comptime Decoder: type) !void {
    var backing: [raw_window_len + 3]u8 = @splat(0xa5);
    const history = backing[1..][0..raw_window_len];
    const scratch = backing[raw_window_len + 1 ..][0..1];
    try t.expectError(error.OutputTooSmall, Decoder.init(.{}, history[0 .. history.len - 1], scratch));
    try t.expectError(error.OutputTooSmall, Decoder.init(.{}, history, scratch[0..0]));
    try t.expectError(error.InvalidBlockPlan, Decoder.initWithDictionary(.{}, history, backing[raw_window_len..], fixtures.dictionary));
    try t.expectError(error.InvalidBlockPlan, Decoder.init(.{ .max_distance = raw_window_len + 1 }, history, scratch));
    try t.expectError(error.IntegerOverflow, Decoder.init(.{ .input_offset = std.math.maxInt(u64), .input_len = 1 }, history, scratch));
    try t.expectError(error.IntegerOverflow, Decoder.init(.{ .output_offset = std.math.maxInt(u64), .expected_output_len = 1 }, history, scratch));
    try t.expect(std.mem.allEqual(u8, &backing, 0xa5));

    var input = SparseInput{ .bytes = &fixtures.empty_raw };
    var output = SparseOutput{ .bytes = &.{}, .base = std.math.maxInt(u64) };
    var discordant = try Decoder.init(.{ .input_offset = input_base, .input_len = fixtures.empty_raw.len + 1 }, history, scratch);
    try t.expectError(error.TruncatedFrame, discordant.pump(input.source(1), output.sink(1)));
    try t.expectEqual(@as(usize, 0), input.calls);

    var empty = try Decoder.init(.{
        .input_offset = input_base,
        .output_offset = output.base,
        .max_output_len = 0,
        .expected_output_len = 0,
    }, history, scratch);
    try t.expectError(error.SourceReadFailed, empty.pump(input.source(0), output.sink(1)));
    try t.expectError(error.SinkWriteFailed, empty.pump(input.source(1), output.sink(0)));
    try t.expectEqual(@as(usize, 0), input.calls);
    const result = try empty.pump(input.source(1), output.sink(1));
    try expectResult(result, input_base, fixtures.empty_raw.len, output.base, 0);
    try t.expectEqual(@as(usize, 0), output.calls);

    var byte: [1]u8 = undefined;
    input = .{ .bytes = &fixtures.stored };
    output = .{ .bytes = &byte, .base = std.math.maxInt(u64) - 1 };
    var overflow = try Decoder.init(.{ .input_offset = input_base, .output_offset = output.base }, history, scratch);
    try t.expectError(error.IntegerOverflow, overflow.pump(input.source(1), output.sink(2)));
    try t.expectEqual(@as(usize, 1), output.position);
    try t.expectEqualSlices(u8, stored_plain[0..1], &byte);
    try t.expectEqual(@as(?u64, null), output.committed_len);
    try t.expectEqual(@as(u8, 0xa5), backing[0]);
    try t.expectEqual(@as(u8, 0xa5), backing[backing.len - 1]);
}

fn dictionaryHistory(comptime Decoder: type) !void {
    var history: [raw_window_len]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var decoded: [fixtures.dictionary.len]u8 = undefined;
    for ([_]usize{ fixtures.dictionary.len, fixtures.dictionary.len - 1 }) |distance| {
        const dictionary = history[1..][0..fixtures.dictionary.len];
        @memcpy(dictionary, fixtures.dictionary);
        var decoder = try Decoder.initWithDictionary(.{
            .input_offset = input_base,
            .output_offset = output_base,
            .max_distance = distance,
        }, &history, &scratch, dictionary);
        var input = SparseInput{ .bytes = &fixtures.tail_match };
        var output = SparseOutput{ .bytes = &decoded, .max_chunk = 1 };
        if (distance < fixtures.dictionary.len) {
            try t.expectError(error.InvalidMatch, decoder.pump(input.source(2), output.sink(3)));
            try t.expectEqual(@as(usize, 0), output.calls);
        } else {
            const result = try decoder.pump(input.source(2), output.sink(3));
            try expectResult(result, input_base, fixtures.tail_match.len, output_base, fixtures.dictionary.len);
            try t.expectEqualSlices(u8, fixtures.dictionary, &decoded);
        }
    }
}

fn deflate64History(comptime Decoder: type) !void {
    const window_len = 64 * 1024;
    // Final fixed block: symbol 285 plus 65535 gives length 65538, distance
    // symbol 31 plus 16383 gives distance 65536, then symbol 256 ends the block.
    const wire = [_]u8{ 0x1b, 0xfd, 0xff, 0xff, 0xff, 0x3f, 0x00 };
    var history: [window_len]u8 = undefined;
    var dictionary: [window_len]u8 = undefined;
    var state: u32 = 0x64df_1a7e;
    for (&dictionary) |*byte| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = @truncate(state >> 24);
    }
    var decoded: [window_len + 2]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var input = SparseInput{ .bytes = &wire };
    var output = SparseOutput{ .bytes = &decoded, .max_chunk = 31 };
    try t.expectError(error.OutputTooSmall, Decoder.init(.{}, history[0..raw_window_len], &scratch));
    var decoder = try Decoder.initWithDictionary(.{
        .input_offset = input_base,
        .output_offset = output_base,
        .max_output_len = decoded.len,
        .expected_output_len = decoded.len,
    }, &history, &scratch, &dictionary);
    const result = try decoder.pump(input.source(3), output.sink(53));
    try expectResult(result, input_base, wire.len, output_base, decoded.len);
    try t.expectEqualSlices(u8, &dictionary, decoded[0..window_len]);
    try t.expectEqualSlices(u8, dictionary[0..2], decoded[window_len..]);
}
