const std = @import("std");
const t = std.testing;
const Count = @import("../../core.zig").StreamCount;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const MetadataEvent = @import("../incremental/metadata_events.zig").Event;
const fixtures = @import("tests/fixtures.zig");

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;

const Fault = struct {
    at: usize,
    mode: enum { fail, zero, excessive },
};

const Input = struct {
    bytes: []const u8,
    allowed_end: ?usize = null,
    max_chunk: usize = std.math.maxInt(usize),
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,

    fn source(self: *Input, max_read_size: usize) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = max_read_size };
    }

    fn readAt(context: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, destination.len);
        const end = self.allowed_end orelse self.bytes.len;
        if (offset != input_base + self.position or destination.len == 0 or destination.len > end - self.position)
            return error.SourceReadFailed;

        var len = @min(destination.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.at) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SourceReadFailed,
                    .zero => 0,
                    .excessive => destination.len + 1,
                };
            }
            len = @min(len, fault.at - self.position);
        }
        @memcpy(destination[0..len], self.bytes[self.position..][0..len]);
        self.position += len;
        return len;
    }
};

const Output = struct {
    bytes: []u8,
    base: u64 = output_base,
    max_chunk: usize = std.math.maxInt(usize),
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,
    committed_len: ?u64 = null,

    fn sink(self: *Output, max_write_size: usize) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = max_write_size };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, bytes.len);
        if (offset != self.base + self.position or bytes.len == 0 or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;

        var len = @min(bytes.len, self.max_chunk);
        if (self.fault) |fault| {
            if (self.position == fault.at) {
                self.fault = null;
                return switch (fault.mode) {
                    .fail => error.SinkWriteFailed,
                    .zero => 0,
                    .excessive => bytes.len + 1,
                };
            }
            len = @min(len, fault.at - self.position);
        }
        @memcpy(self.bytes[self.position..][0..len], bytes[0..len]);
        self.position += len;
        return len;
    }

    fn setLen(context: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(context));
        self.committed_len = length;
    }
};

pub fn contracts(comptime Br: type) !void {
    inline for (.{ Br.SourceDecoder, Br.CopySourceDecoder }) |Decoder| {
        try inPlaceInit(Decoder);
        try prefixAndStrict(Decoder);
        try sourceRetries(Decoder);
        try sinkRetries(Decoder);
        try emptyAndTruncated(Decoder);
        try outputContracts(Decoder);
        try metadata(Decoder);
        try dictionaries(Br, Decoder);
        try configuredAliases(Br, Decoder);
    }
    try ownedBudgets(Br.SourceDecoder);
    try headerScratch(Br);
}

fn optionsAtOffsets(comptime Decoder: type) Decoder.Options {
    return .{ .input_offset = input_base, .output_offset = output_base };
}

fn init(comptime Decoder: type, options: Decoder.Options, history: []u8, scratch: []u8) Decoder.Error!Decoder {
    const Storage = @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.?;
    return Decoder.init(options, if (Storage == std.mem.Allocator) t.allocator else history, scratch);
}

fn inPlaceInit(comptime Decoder: type) !void {
    const Storage = @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.?;
    const decoder = try t.allocator.create(Decoder);
    defer t.allocator.destroy(decoder);
    const storage: Storage = if (Storage == std.mem.Allocator) t.allocator else &.{};
    const alias = std.mem.asBytes(decoder)[0..4];
    @memset(alias, 0xa5);
    const options = optionsAtOffsets(Decoder);
    try t.expectError(error.InvalidBlockPlan, decoder.initInto(options, storage, alias));
    try t.expectEqualSlices(u8, &(@as([4]u8, @splat(0xa5))), alias);

    var scratch: [4]u8 = undefined;
    try decoder.initInto(options, storage, &scratch);
    defer decoder.deinit();
    var input: Input = .{ .bytes = "\x06" };
    var output: Output = .{ .bytes = &.{} };
    try expectResult(try decoder.pump(input.source(1), output.sink(1)), input_base, 1, output_base, 0);
}

fn expectResult(result: anytype, input_offset: u64, input_len: usize, output_offset: u64, output_len: usize) !void {
    comptime {
        if (@TypeOf(result.input_read) != Count or @TypeOf(result.output_written) != Count)
            @compileError("Brotli callback results must use stream counters");
        if (@TypeOf(result.next_input_offset) != u64 or @TypeOf(result.next_output_offset) != u64)
            @compileError("Brotli callback result offsets must be u64");
    }
    try t.expectEqual(@TypeOf(result){
        .input_read = input_len,
        .output_written = output_len,
        .next_input_offset = input_offset + input_len,
        .next_output_offset = output_offset + output_len,
    }, result);
}

fn expectStopped(decoder: anytype, input: *Input, output: *Output, read_size: usize, write_size: usize, err: anyerror) !void {
    const state = decoder.snapshot();
    try t.expect(!state.done);
    const read_calls = input.calls;
    const write_calls = output.calls;
    try t.expectError(err, decoder.pump(input.source(read_size), output.sink(write_size)));
    try t.expectEqualDeep(state, decoder.snapshot());
    try t.expectEqual(read_calls, input.calls);
    try t.expectEqual(write_calls, output.calls);
}

noinline fn prefixAndStrict(comptime Decoder: type) !void {
    // The frozen quality-five stream from incremental/tail_handoff_tests.zig
    // pulls a whole suffix byte into its bit reservoir when offered together.
    const frame = "\x1b\xfa\x00\x00\x8c\xd4\x48\x4d\x73\xbb\xd6\xf1\x4a\x8c\x17\x00\x31\x5a\x00\xb1\x64";
    const plain = ("\x89\x5e\x3a\xf1" ** 63)[0..251];
    const joined = frame ++ "\x17\x17\x17";
    var history: [plain.len]u8 = undefined;
    var scratch: [joined.len]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;

    for ([_]usize{ 1, joined.len }) |read_size| {
        const prefetched = read_size != 1;
        var input: Input = .{ .bytes = joined };
        var output: Output = .{ .bytes = &decoded };
        var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
        defer decoder.deinit();
        const result = try decoder.pump(input.source(read_size), output.sink(1));
        try expectResult(result, input_base, frame.len, output_base, plain.len);
        try t.expectEqualSlices(u8, plain, &decoded);
        try t.expectEqual(if (prefetched) joined.len else frame.len, input.position);
        try t.expectEqual(if (prefetched) 1 else frame.len, input.calls);
        const lookahead = decoder.decodeSnapshot().trailing_input_bytes;
        if (prefetched) try t.expect(lookahead > 0) else try t.expectEqual(@as(usize, 0), lookahead);
        const state = decoder.snapshot();
        try t.expect(state.done);
        try t.expectEqual(result.input_read + @as(Count, lookahead), state.input_read);
        try t.expectEqual(@as(Count, input.position), state.input_read + @as(Count, state.buffered_input));
        try t.expectEqual(result.output_written, state.decoded_output);
        try t.expectEqual(result.output_written, state.output_written);
        try t.expectEqual(@as(usize, 0), state.pending_output);
        const read_calls = input.calls;
        const write_calls = output.calls;
        try t.expectEqual(result, try decoder.pump(input.source(read_size), output.sink(1)));
        try t.expectEqual(read_calls, input.calls);
        try t.expectEqual(write_calls, output.calls);
        try t.expectEqual(@as(?u64, null), output.committed_len);
        try output.sink(1).finish(result.next_output_offset);
        try t.expectEqual(@as(?u64, output_base + plain.len), output.committed_len);
    }

    for ([_]usize{ 1, joined.len }) |read_size| {
        var input: Input = .{ .bytes = joined };
        var output: Output = .{ .bytes = &decoded };
        var options = optionsAtOffsets(Decoder);
        options.decode = .{};
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        try t.expectError(error.TrailingData, decoder.pump(input.source(read_size), output.sink(1)));
        try t.expectEqual(if (read_size == 1) frame.len else joined.len, input.position);
        try t.expectEqual(plain.len, output.position);
        try t.expectEqualSlices(u8, plain, &decoded);
        try expectStopped(&decoder, &input, &output, read_size, 1, error.TrailingData);
    }

    const following = "\x06";
    const concatenated = frame ++ following;
    var input: Input = .{ .bytes = concatenated, .allowed_end = frame.len };
    var output: Output = .{ .bytes = &decoded };
    const result = first: {
        var options = optionsAtOffsets(Decoder);
        options.input_len = frame.len;
        options.decode = .{};
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        break :first try decoder.pump(input.source(scratch.len), output.sink(plain.len));
    };
    try expectResult(result, input_base, frame.len, output_base, plain.len);
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expect(output.calls <= 2);
    try t.expectEqualSlices(u8, plain, &decoded);
    input.allowed_end = null;
    var next = try init(Decoder, .{
        .input_offset = result.next_input_offset,
        .output_offset = result.next_output_offset,
    }, &history, &scratch);
    defer next.deinit();
    try expectResult(try next.pump(input.source(scratch.len), output.sink(1)), result.next_input_offset, following.len, result.next_output_offset, 0);
}

noinline fn sourceRetries(comptime Decoder: type) !void {
    const wire = &fixtures.external;
    const plain = fixtures.external_plain;
    var history: [plain.len]u8 = undefined;
    var scratch: [11]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;
    for ([_]@FieldType(Fault, "mode"){ .fail, .excessive }) |mode| {
        var input: Input = .{ .bytes = wire, .max_chunk = 2, .fault = .{ .at = 7, .mode = mode } };
        var output: Output = .{ .bytes = &decoded, .max_chunk = 3 };
        var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
        defer decoder.deinit();
        const source = input.source(7);
        const sink = output.sink(11);
        try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
        try t.expectEqual(@as(usize, 7), input.position);
        const paused = decoder.snapshot();
        try t.expectEqual(@as(Count, input.position), paused.input_read + @as(Count, paused.buffered_input));
        try t.expect(!paused.done);
        try expectResult(try decoder.pump(source, sink), input_base, wire.len, output_base, plain.len);
        try t.expectEqualSlices(u8, plain, &decoded);
        try t.expectEqual(@as(usize, 7), input.max_request);
        try t.expect(output.max_request > output.max_chunk);
        try t.expect(output.max_request <= sink.max_write_size);
    }
}

noinline fn sinkRetries(comptime Decoder: type) !void {
    const wire = &fixtures.external;
    const plain = fixtures.external_plain;
    var scratch: [wire.len]u8 = undefined;
    var history: [plain.len]u8 = undefined;
    var decoded: [plain.len]u8 = undefined;
    for ([_]@FieldType(Fault, "mode"){ .fail, .zero, .excessive }) |mode| {
        var input: Input = .{ .bytes = wire };
        const fault: Fault = .{ .at = 3, .mode = mode };
        var output: Output = .{ .bytes = &decoded, .fault = fault };
        var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
        defer decoder.deinit();
        const source = input.source(scratch.len);
        const sink = output.sink(11);
        try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
        const paused = decoder.snapshot();
        try t.expect(!paused.done);
        try t.expect(paused.pending_output > 0);
        try t.expectEqual(@as(Count, fault.at), paused.output_written);
        try t.expectEqual(paused.output_written + @as(Count, paused.pending_output), paused.decoded_output);
        try t.expectEqualStrings(plain[0..fault.at], decoded[0..fault.at]);

        output.fault = fault;
        const reads = input.calls;
        try t.expectError(error.SinkWriteFailed, decoder.pump(source, sink));
        try t.expectEqualDeep(paused, decoder.snapshot());
        try t.expectEqual(reads, input.calls);
        try expectResult(try decoder.pump(source, sink), input_base, wire.len, output_base, plain.len);
        try t.expectEqualStrings(plain, &decoded);
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(@as(?u64, null), output.committed_len);
    }
}

noinline fn emptyAndTruncated(comptime Decoder: type) !void {
    var history: [fixtures.external_plain.len]u8 = undefined;
    var scratch: [7]u8 = undefined;
    {
        var input: Input = .{ .bytes = "\x06" };
        var output: Output = .{ .bytes = &.{}, .base = std.math.maxInt(u64) };
        var options = optionsAtOffsets(Decoder);
        options.output_offset = output.base;
        options.decode.max_output_len = 0;
        options.decode.expected_output_len = 0;
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        try t.expectError(error.SourceReadFailed, decoder.pump(input.source(0), output.sink(1)));
        try t.expectError(error.SinkWriteFailed, decoder.pump(input.source(1), output.sink(0)));
        try t.expectEqual(@as(usize, 0), input.calls);
        try expectResult(try decoder.pump(input.source(1), output.sink(1)), input_base, 1, output.base, 0);
        try t.expectEqual(@as(usize, 1), input.calls);
        try t.expectEqual(@as(usize, 0), output.calls);
    }

    const wire = &fixtures.external;
    const truncated = wire.len - 1;
    const cases = [_]struct { bytes: []const u8, len: ?u64 = null, fault: ?Fault = null }{
        .{ .bytes = "" },
        .{ .bytes = wire[0..truncated] },
        .{ .bytes = wire, .len = truncated },
        .{ .bytes = wire, .fault = .{ .at = truncated, .mode = .zero } },
    };
    for (cases) |case| {
        var input: Input = .{ .bytes = case.bytes, .allowed_end = if (case.len) |len| @intCast(len) else null, .fault = case.fault };
        var decoded: [fixtures.external_plain.len]u8 = undefined;
        var output: Output = .{ .bytes = &decoded };
        var options = optionsAtOffsets(Decoder);
        options.input_len = case.len;
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        try t.expectError(error.TruncatedFrame, decoder.pump(input.source(4), output.sink(5)));
        try t.expectEqual(@as(usize, if (case.bytes.len == 0) 0 else truncated), input.position);
        if (case.bytes.len == 0) try t.expectEqual(@as(usize, 0), input.calls);
        try expectStopped(&decoder, &input, &output, 4, 5, error.TruncatedFrame);
    }
}

noinline fn outputContracts(comptime Decoder: type) !void {
    const plain = fixtures.external_plain;
    var ordinary = optionsAtOffsets(Decoder);
    ordinary.decode.max_output_len = plain.len - 1;
    var total = optionsAtOffsets(Decoder);
    total.decode.max_total_output_len = plain.len - 1;
    var pledged = optionsAtOffsets(Decoder);
    pledged.decode.expected_output_len = plain.len + 1;
    try expectDecodeError(Decoder, ordinary, error.OutputLimitExceeded, plain.len - 1);
    try expectDecodeError(Decoder, total, error.OutputLimitExceeded, plain.len - 1);
    try expectDecodeError(Decoder, pledged, error.SizeMismatch, plain.len);
}

noinline fn ownedBudgets(comptime Decoder: type) !void {
    var input_budget = optionsAtOffsets(Decoder);
    input_budget.decode.max_compressed_len = fixtures.external.len - 1;
    try expectDecodeError(Decoder, input_budget, error.OutputLimitExceeded, fixtures.external_plain.len);

    var working_budget = optionsAtOffsets(Decoder);
    working_budget.decode.max_working_memory = 0;
    try expectDecodeError(Decoder, working_budget, error.WorkingMemoryLimitExceeded, 0);
}

noinline fn expectDecodeError(comptime Decoder: type, options: Decoder.Options, err: anyerror, published_limit: usize) !void {
    const plain = fixtures.external_plain;
    var input: Input = .{ .bytes = &fixtures.external };
    var decoded: [plain.len]u8 = undefined;
    var output: Output = .{ .bytes = &decoded };
    var scratch: [fixtures.external.len]u8 = undefined;
    var history: [plain.len]u8 = undefined;
    var decoder = try init(Decoder, options, &history, &scratch);
    defer decoder.deinit();
    try t.expectError(err, decoder.pump(input.source(scratch.len), output.sink(5)));
    try t.expect(output.position <= published_limit);
    try t.expectEqualStrings(plain[0..output.position], decoded[0..output.position]);
    try expectStopped(&decoder, &input, &output, scratch.len, 5, err);
}

const metadata_body = "\x00observe\xff";
const metadata_half = 53;
const MetadataLog = struct {
    output: *const Output,
    start_after: ?usize = null,
    bytes: usize = 0,
    invalid: bool = false,

    fn event(context: ?*anyopaque, item: MetadataEvent) void {
        const self: *MetadataLog = @ptrCast(@alignCast(context.?));
        switch (item) {
            .start => |start| {
                self.invalid = self.invalid or self.start_after != null or start.block_index != 0 or start.final or start.len != metadata_body.len;
                self.start_after = self.output.position;
            },
            .chunk => |chunk| {
                if (self.start_after == null or chunk.block_index != 0 or chunk.offset != self.bytes or
                    chunk.bytes.len > metadata_body.len - self.bytes)
                {
                    self.invalid = true;
                    return;
                }
                self.invalid = self.invalid or !std.mem.eql(u8, chunk.bytes, metadata_body[self.bytes..][0..chunk.bytes.len]);
                self.bytes += chunk.bytes.len;
            },
        }
    }
};

noinline fn metadata(comptime Decoder: type) !void {
    // libbrotli 1.2.0, quality 5. See incremental/tail_handoff_tests.zig.
    const wire = "\x40\x03\x00\x80\x44\x50\x38\x13\x88\x5b\x08\x00\x6f\x62\x73\x65\x72\x76\x65\xff\x41\x03\x00\x40\x42\x28\x9c\x08\xc0\x01";
    const plain = "A" ** metadata_half ++ "B" ** metadata_half;
    var input: Input = .{ .bytes = wire, .max_chunk = 3 };
    var decoded: [plain.len]u8 = undefined;
    var output: Output = .{ .bytes = &decoded, .max_chunk = 3, .fault = .{ .at = 25, .mode = .fail } };
    var log: MetadataLog = .{ .output = &output };
    var captured: [metadata_body.len]u8 = undefined;
    var lengths: [1]usize = undefined;
    var history: [plain.len]u8 = undefined;
    var scratch: [13]u8 = undefined;
    var options = optionsAtOffsets(Decoder);
    options.decode.metadata_output = &captured;
    options.decode.metadata_block_lengths = &lengths;
    options.decode.max_metadata_bytes = metadata_body.len;
    options.decode.max_metadata_blocks = 1;
    var decoder = try init(Decoder, options, &history, &scratch);
    defer decoder.deinit();
    decoder.setMetadataObserver(.{ .context = &log, .on_event = MetadataLog.event });
    try t.expectError(error.SinkWriteFailed, decoder.pump(input.source(11), output.sink(7)));
    try t.expectEqual(@as(?usize, null), log.start_after);
    try expectResult(try decoder.pump(input.source(11), output.sink(7)), input_base, wire.len, output_base, plain.len);
    try t.expectEqualStrings(plain, &decoded);
    try t.expect(!log.invalid);
    try t.expectEqual(@as(?usize, metadata_half), log.start_after);
    try t.expectEqual(metadata_body.len, log.bytes);
    try t.expectEqualStrings(metadata_body, &captured);
    try t.expectEqual([_]usize{metadata_body.len}, lengths);
}

noinline fn dictionaries(comptime Br: type, comptime Decoder: type) !void {
    const plain = fixtures.raw_plain;
    const tail = plain[13..];
    const encoded = [_]u8{ 0x91, 0, tail.len } ++ tail.* ++ [_]u8{ 0, 0 };
    var history: [plain.len]u8 = undefined;
    var scratch: [encoded.len]u8 = encoded;
    var input: Input = .{ .bytes = &fixtures.raw };
    var decoded: [plain.len]u8 = undefined;
    var output: Output = .{ .bytes = &decoded };
    const aliased = try Br.parseSerializedSharedDictionary(&scratch);
    const serialized = try Br.parseSerializedSharedDictionary(&encoded);
    var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
    defer decoder.deinit();
    const before = decoder.snapshot();
    try t.expectError(error.InvalidBlockPlan, decoder.attachRawDictionary(scratch[0..1]));
    try t.expectError(error.InvalidBlockPlan, decoder.attachSerializedDictionary(&aliased));
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqualSlices(u8, &encoded, &scratch);
    try decoder.attachRawDictionary(plain[0..13]);
    try decoder.attachSerializedDictionary(&serialized);
    try expectResult(try decoder.pump(input.source(6), output.sink(7)), input_base, fixtures.raw.len, output_base, plain.len);
    try t.expectEqualStrings(plain, &decoded);
    try t.expectError(error.InvalidStreamState, decoder.attachRawDictionary("late"));
    try t.expectError(error.InvalidStreamState, decoder.attachSerializedDictionary(&serialized));
}

noinline fn configuredAliases(comptime Br: type, comptime Decoder: type) !void {
    const Profile = Br.DecodeMemoryProfile;
    var scratch: [@sizeOf(Profile)]u8 align(@alignOf(Profile)) = @splat(0xa5);
    const profile: *Profile = @ptrCast(&scratch);
    profile.* = .{};
    const before = scratch;
    var history: [fixtures.external_plain.len]u8 = undefined;
    var header = optionsAtOffsets(Decoder);
    header.decode.compressed_header_scratch = scratch[1..];
    var capture = optionsAtOffsets(Decoder);
    capture.decode.metadata_output = scratch[1..];
    var memory = optionsAtOffsets(Decoder);
    memory.decode.decode.memory_profile = profile;
    var dictionary = optionsAtOffsets(Decoder);
    const prefixes = [_][]const u8{scratch[1..2]};
    dictionary.decode.decode.shared_dictionary.raw_prefixes = &prefixes;
    var descriptors = [_][]const u8{fixtures.raw_plain};
    var descriptor_options = optionsAtOffsets(Decoder);
    descriptor_options.decode.decode.shared_dictionary.raw_prefixes = &descriptors;
    for ([_]Decoder.Options{ header, capture, memory, dictionary }) |options|
        try rejectAlias(Decoder, options, &history, &scratch);
    try rejectAlias(Decoder, descriptor_options, &history, std.mem.asBytes(&descriptors));
    try t.expectEqualSlices(u8, &before, &scratch);
}

fn rejectAlias(comptime Decoder: type, options: Decoder.Options, history: []u8, scratch: []u8) !void {
    var input: Input = .{ .bytes = &fixtures.external };
    var output: Output = .{ .bytes = &.{} };
    if (init(Decoder, options, history, scratch)) |decoder_value| {
        var decoder = decoder_value;
        defer decoder.deinit();
        try t.expectError(error.InvalidBlockPlan, decoder.pump(input.source(1), output.sink(1)));
    } else |err| {
        try t.expectEqual(error.InvalidBlockPlan, err);
    }
    try t.expectEqual(@as(usize, 0), input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);
}

noinline fn headerScratch(comptime Br: type) !void {
    const Decoder = Br.CopySourceDecoder;
    const wire = try Br.IncrementalTestSupport.encodeLargeCompressedHeader(t.allocator);
    defer t.allocator.free(wire);
    const scratch = try t.allocator.alloc(u8, wire.len);
    defer t.allocator.free(scratch);
    const disjoint = try t.allocator.alloc(u8, wire.len);
    defer t.allocator.free(disjoint);
    var history: [1]u8 = undefined;
    try rejectAlias(Decoder, optionsAtOffsets(Decoder), &history, &history);
    var decoder = try Decoder.init(optionsAtOffsets(Decoder), &history, scratch);
    defer decoder.deinit();
    var input: Input = .{ .bytes = wire };
    var decoded: [1]u8 = @splat(0xa5);
    var output: Output = .{ .bytes = &decoded };
    const source = input.source(scratch.len);
    const sink = output.sink(8);
    try t.expectError(error.UnsupportedBrotliFeature, decoder.pump(source, sink));
    const before = decoder.decodeSnapshot();
    const paused = decoder.snapshot();
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectEqual(@as(usize, 0), output.calls);
    try t.expect(paused.buffered_input > 0);
    try t.expectEqual(@as(Count, wire.len), paused.input_read + @as(Count, paused.buffered_input));
    try t.expectError(error.InvalidBlockPlan, decoder.replaceCompressedHeaderScratch(scratch));
    try t.expectEqualDeep(before, decoder.decodeSnapshot());
    try t.expectEqualSlices(u8, wire, scratch);
    try decoder.replaceCompressedHeaderScratch(disjoint);
    try t.expectEqual(disjoint.len, decoder.decodeSnapshot().compressed_header_capacity);
    try expectResult(try decoder.pump(source, sink), input_base, wire.len, output_base, decoded.len);
    try t.expectEqual(@as(usize, 1), input.calls);
    try t.expectEqualStrings("x", &decoded);
}
