const std = @import("std");
const t = std.testing;
const Count = @import("../../core.zig").StreamCount;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const window_len = 32 * 1024;
const gzip_header = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff";
const zlib_literal = "\x78\x01" ++ fixtures.literal ++ "\x00\x42\x00\x42";
const zlib_stored = "\x78\x01" ++ fixtures.stored ++ "\x02\x4d\x01\x27";
const gzip_literal = gzip_header ++ fixtures.literal ++ "\x8b\x9e\xd9\xd3\x01\x00\x00\x00";
const gzip_stored = gzip_header ++ fixtures.stored ++ "\xc2\x41\x24\x35\x03\x00\x00\x00";

const Fault = struct {
    offset: usize,
    mode: Mode,

    const Mode = enum { fail, zero, excessive };
};

const Input = struct {
    bytes: []const u8,
    allowed_end: ?usize = null,
    max_chunk: usize = std.math.maxInt(usize),
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_requested: usize = 0,

    fn source(self: *Input, max_read_size: usize) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = max_read_size };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.max_requested = @max(self.max_requested, output.len);
        const end = self.allowed_end orelse self.bytes.len;
        if (offset != input_base + self.position or output.len == 0 or
            self.position > end or output.len > end - self.position) return error.SourceReadFailed;
        var amount = @min(output.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.offset) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SourceReadFailed,
                    .zero => 0,
                    .excessive => output.len + 1,
                };
            }
            amount = @min(amount, fault.offset - self.position);
        }
        @memcpy(output[0..amount], self.bytes[self.position..][0..amount]);
        self.position += amount;
        return amount;
    }
};

const Output = struct {
    bytes: []u8,
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_requested: usize = 0,
    committed_len: ?u64 = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 2 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.calls += 1;
        self.max_requested = @max(self.max_requested, input.len);
        if (offset != output_base + self.position or input.len == 0 or
            input.len > self.bytes.len - self.position) return error.SinkWriteFailed;
        if (self.fault) |fault| {
            if (self.position == fault.offset) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SinkWriteFailed,
                    .zero => 0,
                    .excessive => input.len + 1,
                };
            }
        }
        self.bytes[self.position] = input[0];
        self.position += 1;
        return 1;
    }

    fn setLen(raw: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.committed_len = length;
    }
};

pub fn contracts(comptime D: type) !void {
    try wrapperContracts(D.ZlibSourceDecoder, zlib_literal, zlib_stored);
    try wrapperContracts(D.GzipSourceDecoder, gzip_literal, gzip_stored);
    try trailerErrors(D.ZlibSourceDecoder, zlib_stored, 4, error.ChecksumMismatch);
    try trailerErrors(D.GzipSourceDecoder, gzip_stored, 8, error.ChecksumMismatch);
    try trailerErrors(D.GzipSourceDecoder, gzip_stored, 4, error.SizeMismatch);
    try gzipPadding(D);
    try dictionaryRecovery(D);
    try registeredDictionaries(D);
}

fn expectResult(result: anytype, input_start: usize, input_len: usize, output_start: usize, output_len: usize) !void {
    try t.expectEqual(@TypeOf(result){
        .input_read = @as(Count, input_len),
        .output_written = @as(Count, output_len),
        .next_input_offset = input_base + input_start + input_len,
        .next_output_offset = output_base + output_start + output_len,
    }, result);
}

fn expectDone(decoder: anytype, output: *const Output, expected: []const u8) !void {
    const state = decoder.snapshot();
    try t.expect(state.done);
    try t.expectEqual(@as(Count, expected.len), state.decoded_output);
    try t.expectEqual(@as(Count, expected.len), state.output_written);
    try t.expectEqual(@as(usize, 0), state.pending_output);
    try t.expectEqual(expected.len, output.position);
    try t.expectEqualSlices(u8, expected, output.bytes[0..output.position]);
    try t.expectEqual(@as(?u64, null), output.committed_len);
}

fn expectReadAccounting(decoder: anytype, input: *const Input) !void {
    const state = decoder.snapshot();
    try t.expectEqual(@as(Count, input.position), state.input_read + @as(Count, state.buffered_input));
}

fn wrapperContracts(comptime Decoder: type, comptime first: []const u8, comptime second: []const u8) !void {
    try prefixHandoff(Decoder, first, second);
    try strictSuffix(Decoder, first, second);
    try concatenation(Decoder, first, second);
    try callbackRetries(Decoder, second);
}

fn prefixHandoff(comptime Decoder: type, comptime first: []const u8, comptime second: []const u8) !void {
    const wire = first ++ second;
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: ["Aabc".len]u8 = undefined;
    var input = Input{ .bytes = wire };
    var output = Output{ .bytes = &decoded };
    const source = input.source(scratch.len);
    const sink = output.sink();
    var prefix = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);
    const first_result = try prefix.pump(source, sink);
    try expectResult(first_result, 0, first.len, 0, 1);
    try expectDone(&prefix, &output, "A");
    try t.expectEqual(wire.len, input.position);
    const read_calls = input.calls;
    const write_calls = output.calls;
    try t.expectEqual(first_result, try prefix.pump(source, sink));
    try t.expectEqual(read_calls, input.calls);
    try t.expectEqual(write_calls, output.calls);

    input.position = first.len;
    input.max_chunk = 1;
    input.max_requested = 0;
    var next = try Decoder.init(.{
        .input_offset = first_result.next_input_offset,
        .output_offset = first_result.next_output_offset,
        .decode = .{ .expected_output_len = 3 },
    }, &history, scratch[0..5]);
    const next_result = try next.pump(input.source(3), sink);
    try expectResult(next_result, first.len, second.len, 1, 3);
    try t.expectEqual(wire.len, input.position);
    try t.expectEqual(@as(usize, 3), input.max_requested);
    try t.expectEqualSlices(u8, "Aabc", &decoded);
    try t.expectEqual(@as(?u64, null), output.committed_len);
    try sink.finish(next_result.next_output_offset);
    try t.expectEqual(@as(?u64, output_base + decoded.len), output.committed_len);
}

fn strictSuffix(comptime Decoder: type, comptime first: []const u8, comptime second: []const u8) !void {
    const wire = first ++ second;
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [1]u8 = undefined;
    const options: Decoder.Options = .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_trailing_data = false },
    };
    // Detect trailing bytes even when the final read stops at the first footer.
    for ([_]usize{ 1, wire.len }) |quantum| {
        var input = Input{ .bytes = wire };
        var output = Output{ .bytes = &decoded };
        var decoder = try Decoder.init(options, &history, &scratch);
        try expectFailure(&decoder, &input, &output, quantum, error.TrailingData);
    }

    var input = Input{ .bytes = wire, .allowed_end = first.len };
    var output = Output{ .bytes = &decoded };
    var bounded_options = options;
    bounded_options.input_len = first.len;
    var bounded = try Decoder.init(bounded_options, &history, &scratch);
    try expectResult(try bounded.pump(input.source(scratch.len), output.sink()), 0, first.len, 0, 1);
    try t.expectEqual(first.len, input.position);
    try expectDone(&bounded, &output, "A");
}

fn concatenation(comptime Decoder: type, comptime first: []const u8, comptime second: []const u8) !void {
    const members = first ++ second;
    const plausible = second[0..1];
    const split_suffix = plausible ++ "\xfftail";
    const cases = [_]struct { bytes: []const u8, consumed: usize, plain: []const u8, fetched: usize }{
        .{ .bytes = first ++ split_suffix, .consumed = first.len, .plain = "A", .fetched = first.len + 2 },
        .{ .bytes = first ++ plausible, .consumed = first.len, .plain = "A", .fetched = first.len + 1 },
        .{ .bytes = members, .consumed = members.len, .plain = "Aabc", .fetched = members.len },
        .{ .bytes = members ++ split_suffix, .consumed = members.len, .plain = "Aabc", .fetched = members.len + 2 },
    };
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: ["Aabc".len]u8 = undefined;
    const options: Decoder.Options = .{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    };
    for (cases) |case| {
        var input = Input{ .bytes = case.bytes, .max_chunk = 1 };
        var output = Output{ .bytes = decoded[0..case.plain.len] };
        var exact_options = options;
        exact_options.decode.expected_output_len = case.plain.len;
        var decoder = try Decoder.init(exact_options, &history, &scratch);
        try expectResult(try decoder.pump(input.source(7), output.sink()), 0, case.consumed, 0, case.plain.len);
        try t.expectEqual(case.fetched, input.position);
        try expectDone(&decoder, &output, case.plain);
    }

    // Two matching signature bytes commit to the next member, including at EOF.
    var input = Input{ .bytes = first ++ second[0..2], .max_chunk = 1 };
    var output = Output{ .bytes = &decoded };
    var committed = try Decoder.init(options, &history, &scratch);
    try expectFailure(&committed, &input, &output, 7, error.TruncatedFrame);
    try t.expectEqual(input.bytes.len, input.position);
    try t.expectEqual(@as(usize, 1), output.position);

    input = .{ .bytes = members, .max_chunk = 1 };
    output = .{ .bytes = &decoded };
    var wrong_size = options;
    wrong_size.decode.expected_output_len = decoded.len + 1;
    var exact = try Decoder.init(wrong_size, &history, &scratch);
    try expectFailure(&exact, &input, &output, 7, error.SizeMismatch);
}

fn callbackRetries(comptime Decoder: type, comptime wire: []const u8) !void {
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [3]u8 = undefined;
    const options: Decoder.Options = .{ .input_offset = input_base, .output_offset = output_base };
    for ([_]Fault.Mode{ .fail, .excessive }) |mode| {
        var input = Input{ .bytes = wire, .max_chunk = 2, .fault = .{ .offset = wire.len - 1, .mode = mode } };
        var output = Output{ .bytes = &decoded };
        const source = input.source(7);
        const sink = output.sink();
        var decoder = try Decoder.init(options, &history, &scratch);
        try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
        try t.expectEqual(wire.len - 1, input.position);
        try t.expectEqual(decoded.len, output.position);
        try expectReadAccounting(&decoder, &input);
        try t.expect(!decoder.snapshot().done);
        try expectResult(try decoder.pump(source, sink), 0, wire.len, 0, decoded.len);
        try expectDone(&decoder, &output, "abc");
    }

    for ([_]Fault.Mode{ .fail, .zero, .excessive }) |mode| {
        var input = Input{ .bytes = wire };
        var output = Output{ .bytes = &decoded, .fault = .{ .offset = 1, .mode = mode } };
        const source = input.source(scratch.len);
        const sink = output.sink();
        var decoder = try Decoder.init(options, &history, &scratch);
        try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
        try expectReadAccounting(&decoder, &input);
        const paused = decoder.snapshot();
        try t.expect(!paused.done);
        try t.expectEqual(@as(Count, 1), paused.output_written);
        try t.expectEqual(@as(usize, 1), output.position);
        try t.expect(paused.pending_output != 0);
        try t.expectEqual(paused.decoded_output, paused.output_written + @as(Count, paused.pending_output));
        try t.expectEqualSlices(u8, "a", decoded[0..1]);
        const read_calls = input.calls;
        try expectResult(try decoder.pump(source, sink), 0, wire.len, 0, decoded.len);
        try t.expectEqual(read_calls, input.calls);
        try t.expectEqual(@as(usize, 2), output.max_requested);
        try expectDone(&decoder, &output, "abc");
    }
}

fn expectFailure(decoder: anytype, input: *Input, output: *Output, read_size: usize, expected: anyerror) !void {
    const source = input.source(read_size);
    const sink = output.sink();
    try t.expectError(expected, decoder.pump(source, sink));
    const failed = decoder.snapshot();
    try t.expect(!failed.done);
    const reads = input.calls;
    const writes = output.calls;
    try t.expectError(expected, decoder.pump(source, sink));
    try t.expectEqual(failed, decoder.snapshot());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);
}

fn trailerErrors(comptime Decoder: type, comptime fixture: []const u8, from_end: usize, expected: Decoder.Error) !void {
    var wire = fixture[0..fixture.len].*;
    wire[wire.len - from_end] ^= 1;
    var decoded: [3]u8 = undefined;
    var history: [window_len]u8 = undefined;
    var scratch: [fixture.len]u8 = undefined;
    // Application output must precede footer validation even when both are
    // already present in the same input slice.
    for ([_]usize{ 1, scratch.len }) |quantum| {
        var input = Input{ .bytes = &wire };
        var output = Output{ .bytes = &decoded };
        var decoder = try Decoder.init(.{ .input_offset = input_base, .output_offset = output_base }, &history, &scratch);
        try expectFailure(&decoder, &input, &output, quantum, expected);
        try t.expectEqual(@as(Count, decoded.len), decoder.snapshot().output_written);
        try t.expectEqualStrings("abc", &decoded);
    }
}

fn gzipPadding(comptime D: type) !void {
    const padding = "\x00\x00\x00";
    const padded = gzip_stored ++ padding;
    const invalid = gzip_stored ++ padding ++ gzip_literal;
    var history: [window_len]u8 = undefined;
    var scratch: [16]u8 = undefined;
    var decoded: [3]u8 = undefined;
    const Decoder = D.GzipSourceDecoder;

    var input = Input{ .bytes = padded, .max_chunk = 1 };
    var output = Output{ .bytes = &decoded };
    const prefix: Decoder.Options = .{ .input_offset = input_base, .output_offset = output_base };
    var decoder = try Decoder.init(prefix, &history, &scratch);
    try expectResult(try decoder.pump(input.source(scratch.len), output.sink()), 0, gzip_stored.len, 0, decoded.len);
    try t.expectEqual(gzip_stored.len, input.position);

    input = .{ .bytes = padded, .max_chunk = 1 };
    output = .{ .bytes = &decoded };
    const strict_child = try D.GzipIncrementalDecoder.init(.{}, &history);
    var strict = try Decoder.initFromDecoder(.{ .input_offset = input_base, .output_offset = output_base }, strict_child, &scratch);
    try expectFailure(&strict, &input, &output, scratch.len, error.TrailingData);

    var options = prefix;
    options.decode.allow_trailing_zero_padding = true;
    try t.expectError(error.InvalidBlockPlan, Decoder.init(options, &history, &scratch));
    options.decode.allow_trailing_data = false;
    options.decode.expected_output_len = decoded.len;

    input = .{ .bytes = padded, .max_chunk = 1 };
    output = .{ .bytes = &decoded };
    decoder = try Decoder.init(options, &history, &scratch);
    try expectResult(try decoder.pump(input.source(scratch.len), output.sink()), 0, padded.len, 0, decoded.len);
    try expectDone(&decoder, &output, "abc");
    try t.expectEqual(padded.len, input.position);

    input = .{ .bytes = invalid, .max_chunk = 1 };
    output = .{ .bytes = &decoded };
    options.decode.allow_concatenated = true;
    decoder = try Decoder.init(options, &history, &scratch);
    try expectFailure(&decoder, &input, &output, scratch.len, error.TrailingData);
    try t.expectEqual(padded.len + 1, input.position);
}

const dictionary_frame = fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);
const dictionary_wire = zlib_literal ++ dictionary_frame.bytes[0..dictionary_frame.len];
const dictionary_plain = "A" ++ fixtures.dictionary;

fn dictionaryRecovery(comptime D: type) !void {
    const wire = dictionary_wire ++ "tail";
    var history: [window_len]u8 = undefined;
    var scratch: [wire.len]u8 = undefined;
    var decoded: [dictionary_plain.len]u8 = undefined;
    var input = Input{ .bytes = wire };
    var output = Output{ .bytes = &decoded };
    const source = input.source(scratch.len);
    const sink = output.sink();
    var decoder = try D.ZlibSourceDecoder.init(.{
        .input_offset = input_base,
        .output_offset = output_base,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true },
    }, &history, &scratch);

    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    const paused = decoder.snapshot();
    try t.expectEqual(@as(Count, zlib_literal.len + 6), paused.input_read);
    try t.expectEqual(@as(Count, 1), paused.output_written);
    try expectReadAccounting(&decoder, &input);
    try t.expectEqualSlices(u8, "A", decoded[0..1]);
    try t.expect(!paused.done);
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong"));
    const reads = input.calls;
    const writes = output.calls;
    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(paused, decoder.snapshot());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);

    try decoder.provideDictionary(fixtures.dictionary);
    try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
    try expectResult(try decoder.pump(source, sink), 0, dictionary_wire.len, 0, decoded.len);
    try t.expectEqual(reads, input.calls);
    try expectDone(&decoder, &output, dictionary_plain);
}

fn registeredDictionaries(comptime D: type) !void {
    const wire = dictionary_wire ++ "tail";
    var history: [window_len]u8 = undefined;
    var scratch: [8]u8 = undefined;
    var decoded: [dictionary_plain.len]u8 = undefined;
    const Child = D.ZlibIncrementalDecoder;
    const options: Child.Options = .{ .allow_concatenated = true, .expected_output_len = decoded.len };
    var dictionary = fixtures.dictionary[0..fixtures.dictionary.len].*;
    const prepared = D.ZlibPreparedDictionary.init(&dictionary);
    var entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.preparedEntry(prepared)};
    const set = D.ZlibDictionarySet.fromEntries(&entries);
    const range: D.SourceRangeOptions = .{
        .input_offset = input_base,
        .input_len = dictionary_wire.len,
        .output_offset = output_base,
    };
    const modes = [_]enum { bytes, prepared, set }{ .bytes, .prepared, .set };
    for (modes) |mode| {
        const child = switch (mode) {
            .bytes => try Child.initWithDictionary(options, &history, &dictionary),
            .prepared => try Child.initWithPreparedDictionary(options, &history, prepared),
            .set => try Child.initWithDictionarySet(options, &history, set),
        };
        try t.expectError(error.InvalidBlockPlan, D.ZlibSourceDecoder.initFromDecoder(range, child, &dictionary));
        if (mode == .set)
            try t.expectError(error.InvalidBlockPlan, D.ZlibSourceDecoder.initFromDecoder(range, child, std.mem.asBytes(&entries)));
        var decoder = try D.ZlibSourceDecoder.initFromDecoder(range, child, &scratch);
        var input = Input{ .bytes = wire, .allowed_end = dictionary_wire.len, .max_chunk = 2 };
        var output = Output{ .bytes = &decoded };
        try expectResult(try decoder.pump(input.source(scratch.len), output.sink()), 0, dictionary_wire.len, 0, decoded.len);
        try t.expectEqual(dictionary_wire.len, input.position);
        try t.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
        try expectDone(&decoder, &output, dictionary_plain);
    }
}
