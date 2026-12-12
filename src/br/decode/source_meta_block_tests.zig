const std = @import("std");
const core = @import("../../core.zig");
const t = std.testing;
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const MetadataEvent = @import("../incremental/metadata_events.zig").Event;

const input_base: u64 = (1 << 32) + 37;
const output_base: u64 = (1 << 33) + 79;

pub fn contracts(comptime B: type) !void {
    inline for (.{ B.SourceDecoder, B.CopySourceDecoder }) |Decoder| {
        try mixedBlocks(Decoder);
        try compressedCopies(B, Decoder);
        try retryBoundary(Decoder);
        try finalCompressed(Decoder);
        try emptyAndFinalMetadata(Decoder);
        try retryStoredOutput(Decoder);
        try retryDependentOutput(B, Decoder);
    }
    inline for (.{ B.IncrementalStreamDecoder, B.IncrementalCopyStreamDecoder }) |Decoder|
        try retryIncrementalOutput(Decoder);
}

const Input = struct {
    bytes: []const u8,
    position: usize = 0,
    calls: usize = 0,

    fn source(self: *Input, max_read_size: usize) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = max_read_size };
    }

    fn readAt(context: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (offset != input_base + self.position or destination.len > self.bytes.len - self.position)
            return error.SourceReadFailed;
        const end = self.position + destination.len;
        @memcpy(destination, self.bytes[self.position..end]);
        self.position = end;
        return destination.len;
    }
};

const Output = struct {
    bytes: []u8,
    writable_prefix: ?usize = null,
    position: usize = 0,
    calls: usize = 0,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (offset != output_base + self.position or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        const len = @min(bytes.len, (self.writable_prefix orelse self.bytes.len) - self.position);
        if (len == 0) return error.SinkWriteFailed;
        const end = self.position + len;
        @memcpy(self.bytes[self.position..end], bytes[0..len]);
        self.position = end;
        return len;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

const MetadataLog = struct {
    starts: usize = 0,
    bytes: usize = 0,

    fn event(context: ?*anyopaque, item: MetadataEvent) void {
        const self: *MetadataLog = @ptrCast(@alignCast(context.?));
        switch (item) {
            .start => self.starts += 1,
            .chunk => |chunk| self.bytes += chunk.bytes.len,
        }
    }
};

const Wire = struct {
    bytes: [64]u8 = @splat(0),
    bits: usize = 0,

    fn hello(final: bool) Wire {
        // The RFC WBITS=16 and insert-only "hello" prefix from
        // incremental/metadata_event_tests.zig occupies exactly 105 bits.
        const prefix = "\x40\x00\x00\x00\x34\x5a\x19\xdb\x9b\x40\x21\x00\xa9\x01";
        var wire: Wire = .{ .bits = 105 };
        @memcpy(wire.bytes[0..prefix.len], prefix);
        // ISLASTEMPTY replaces the nonfinal ISUNCOMPRESSED bit, shifting
        // MLEN by one bit while leaving the compressed payload in place.
        if (final) wire.bytes[0] = 0x82;
        return wire;
    }

    fn put(self: *Wire, value: u16, width: usize) void {
        for (0..width) |index| {
            const bit: u8 = @intCast((value >> @as(u4, @intCast(index))) & 1);
            self.bytes[self.bits / 8] |= bit << @as(u3, @intCast(self.bits % 8));
            self.bits += 1;
        }
    }

    fn body(self: *Wire, payload: []const u8) void {
        const start = (self.bits + 7) / 8;
        @memcpy(self.bytes[start..][0..payload.len], payload);
        self.bits = (start + payload.len) * 8;
    }

    fn metadata(self: *Wire, payload: []const u8) void {
        self.put(0, 1); // Nonfinal.
        self.put(3, 2); // Metadata MNIBBLES.
        self.put(0, 1); // Reserved.
        self.put(@intFromBool(payload.len != 0), 2);
        if (payload.len != 0) self.put(@intCast(payload.len - 1), 8);
        self.body(payload);
    }

    fn stored(self: *Wire, payload: []const u8) void {
        self.put(0, 1); // Nonfinal.
        self.put(0, 2); // Four length nibbles.
        self.put(@intCast(payload.len - 1), 16);
        self.put(1, 1); // Uncompressed.
        self.body(payload);
    }

    fn slice(self: *const Wire) []const u8 {
        return self.bytes[0 .. (self.bits + 7) / 8];
    }
};

const Mixed = struct {
    const tag = "\x00tag\xff";
    const tail = "XYZ";
    const plain = "hello" ++ tail;

    wire: Wire,
    compressed_end: usize,
    metadata_end: usize,
    empty_metadata_end: usize,
    stored_end: usize,

    fn init() Mixed {
        var wire = Wire.hello(false);
        const compressed_end = wire.bits;
        wire.metadata(tag);
        const metadata_end = wire.bits;
        wire.metadata("");
        const empty_metadata_end = wire.bits;
        wire.stored(tail);
        const stored_end = wire.bits;
        wire.put(3, 2); // Final empty marker.
        return .{
            .wire = wire,
            .compressed_end = compressed_end,
            .metadata_end = metadata_end,
            .empty_metadata_end = empty_metadata_end,
            .stored_end = stored_end,
        };
    }
};

fn optionsAtOffsets(comptime Decoder: type) Decoder.Options {
    return .{ .input_offset = input_base, .output_offset = output_base };
}

fn init(comptime Decoder: type, options: Decoder.Options, history: []u8, scratch: []u8) Decoder.Error!Decoder {
    const Storage = @typeInfo(@TypeOf(Decoder.init)).@"fn".params[1].type.?;
    return Decoder.init(options, if (Storage == std.mem.Allocator) t.allocator else history, scratch);
}

fn expectBlock(result: anytype, comptime kind: anytype, compressed_bits: usize, decoded: u64, final: bool) !void {
    try t.expect(result == .meta_block);
    const block = result.meta_block;
    comptime {
        if (@bitSizeOf(@TypeOf(block.compressed_byte_offset)) != 64 or @bitSizeOf(@TypeOf(block.decoded_offset)) != 64 or
            @TypeOf(block.compressed_bit_offset) != u3) @compileError("Brotli meta-block offsets must have stream-wide byte and decoded counts and a sub-byte bit offset");
    }
    try t.expectEqualDeep(@TypeOf(block){
        .compressed_byte_offset = compressed_bits / 8,
        .compressed_bit_offset = @intCast(compressed_bits % 8),
        .decoded_offset = decoded,
        .kind = kind,
        .final = final,
    }, block);
}

fn expectDone(result: anytype, frame_len: usize, decoded_len: usize) !void {
    try t.expect(result == .done);
    try expectResult(result.done, frame_len, decoded_len);
}

fn expectResult(result: anytype, frame_len: usize, decoded_len: usize) !void {
    try t.expectEqualDeep(@TypeOf(result){
        .input_read = frame_len,
        .output_written = decoded_len,
        .next_input_offset = input_base + frame_len,
        .next_output_offset = output_base + decoded_len,
    }, result);
}

noinline fn mixedBlocks(comptime Decoder: type) !void {
    const fixture = Mixed.init();
    const wire = fixture.wire.slice();
    var history: [Mixed.plain.len]u8 = undefined;
    var scratch: [64]u8 = undefined;
    var decoded: [Mixed.plain.len]u8 = undefined;
    for ([_]usize{ 1, scratch.len }) |read_size| {
        var input: Input = .{ .bytes = wire };
        var output: Output = .{ .bytes = &decoded };
        var captured: [Mixed.tag.len]u8 = @splat(0xa5);
        var lengths: [2]usize = @splat(std.math.maxInt(usize));
        var log: MetadataLog = .{};
        var options = optionsAtOffsets(Decoder);
        options.decode.metadata_output = &captured;
        options.decode.metadata_block_lengths = &lengths;
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        decoder.setMetadataObserver(.{ .context = &log, .on_event = MetadataLog.event });
        const source = input.source(read_size);
        const sink = output.sink();

        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .compressed, fixture.compressed_end, 5, false);
        try t.expectEqualStrings("hello", decoded[0..output.position]);
        try t.expectEqual(@as(usize, 0), log.starts);
        try t.expectEqual(@as(usize, 0), log.bytes);
        if (read_size == scratch.len) {
            try t.expectEqual(wire.len, input.position);
            try t.expectEqual(@as(usize, 1), input.calls);
        }
        const writes = output.calls;

        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .metadata, fixture.metadata_end, 5, false);
        try t.expectEqual(@as(usize, 1), log.starts);
        try t.expectEqual(Mixed.tag.len, log.bytes);
        try t.expectEqualStrings(Mixed.tag, &captured);
        try t.expectEqual([_]usize{ Mixed.tag.len, std.math.maxInt(usize) }, lengths);

        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .metadata, fixture.empty_metadata_end, 5, false);
        try t.expectEqual(@as(usize, 2), log.starts);
        try t.expectEqual(Mixed.tag.len, log.bytes);
        try t.expectEqual([_]usize{ Mixed.tag.len, 0 }, lengths);
        try t.expectEqual(writes, output.calls);
        try t.expectEqual(@as(u64, 5), decoder.snapshot().decoded_output);

        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .uncompressed, fixture.stored_end, Mixed.plain.len, false);
        try t.expectEqualStrings(Mixed.plain, decoded[0..output.position]);
        try t.expect(!decoder.snapshot().done);
        try expectDone(try decoder.pumpNextMetaBlock(source, sink), wire.len, Mixed.plain.len);
    }
}

noinline fn compressedCopies(comptime B: type, comptime Decoder: type) !void {
    // The second copy uses the recent distance installed by the first block.
    const wire = try B.IncrementalTestSupport.encodeCompressedCopiesAcrossMetaBlocks(t.allocator);
    defer t.allocator.free(wire);
    // One window bit, then 20 meta-header bits, 67 prefix-header bits,
    // and two command/distance bits per block.
    const block_bits = 20 + 67 + 2;
    var history: [5]u8 = undefined;
    var decoded: [5]u8 = undefined;
    var scratch: [1]u8 = undefined;
    var input: Input = .{ .bytes = wire };
    var output: Output = .{ .bytes = &decoded };
    var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
    defer decoder.deinit();
    const source = input.source(1);
    const sink = output.sink();

    try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .compressed, 1 + block_bits, 3, false);
    try t.expectEqualStrings("aaa", decoded[0..output.position]);
    try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .compressed, 1 + 2 * block_bits, 5, true);
    try t.expectEqualStrings("aaaaa", decoded[0..output.position]);
    try expectDone(try decoder.pumpNextMetaBlock(source, sink), wire.len, decoded.len);
}

noinline fn retryBoundary(comptime Decoder: type) !void {
    const fixture = Mixed.init();
    const wire = fixture.wire.slice();
    var history: [Mixed.plain.len]u8 = undefined;
    var scratch: [64]u8 = undefined;
    var decoded: [Mixed.plain.len]u8 = undefined;
    var input: Input = .{ .bytes = wire };
    var output: Output = .{ .bytes = &decoded, .writable_prefix = 2 };
    var log: MetadataLog = .{};
    var decoder = try init(Decoder, optionsAtOffsets(Decoder), &history, &scratch);
    defer decoder.deinit();
    decoder.setMetadataObserver(.{ .context = &log, .on_event = MetadataLog.event });
    const source = input.source(scratch.len);
    const sink = output.sink();

    try t.expectError(error.SinkWriteFailed, decoder.pumpNextMetaBlock(source, sink));
    try t.expectEqualStrings("he", decoded[0..output.position]);
    const paused = decoder.snapshot();
    try t.expectEqual(@as(u64, 5), paused.decoded_output);
    try t.expectEqual(@as(u64, 2), paused.output_written);
    try t.expectEqual(@as(usize, 3), paused.pending_output);
    try t.expectEqual(@as(usize, 0), log.starts);
    const reads = input.calls;
    const writes = output.calls;

    output.writable_prefix = null;
    try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
    try t.expectEqualDeep(paused, decoder.snapshot());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);
    try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .compressed, fixture.compressed_end, 5, false);
    try t.expectEqualStrings("hello", decoded[0..output.position]);
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(@as(usize, 0), log.starts);

    try expectResult(try decoder.pump(source, sink), wire.len, Mixed.plain.len);
    try t.expectEqualStrings(Mixed.plain, decoded[0..output.position]);
    try t.expectEqual(@as(usize, 2), log.starts);
    try t.expectEqual(reads, input.calls);
    const final_writes = output.calls;
    try expectDone(try decoder.pumpNextMetaBlock(source, sink), wire.len, Mixed.plain.len);
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(final_writes, output.calls);
}

noinline fn finalCompressed(comptime Decoder: type) !void {
    const Case = enum { valid, bad_padding, prefix_with_suffix, strict_with_suffix };
    for (std.enums.values(Case)) |case| {
        var wire = Wire.hello(true);
        const compressed_end = wire.bits;
        const frame_len = wire.slice().len;
        if (case == .bad_padding) wire.bytes[frame_len - 1] |= 0x80;
        if (case == .prefix_with_suffix or case == .strict_with_suffix) wire.body("suffix");
        var input: Input = .{ .bytes = wire.slice() };
        var history: [5]u8 = undefined;
        var scratch: [64]u8 = undefined;
        var decoded: [5]u8 = undefined;
        var output: Output = .{ .bytes = &decoded };
        var options = optionsAtOffsets(Decoder);
        options.decode.allow_trailing_data = case != .strict_with_suffix;
        if (comptime @hasField(@TypeOf(options.decode), "expected_compressed_len")) {
            if (case == .valid) options.decode.expected_compressed_len = frame_len;
        }
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        const source = input.source(scratch.len);
        const sink = output.sink();

        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .compressed, compressed_end, 5, true);
        try t.expectEqualStrings("hello", decoded[0..output.position]);
        try t.expect(!decoder.snapshot().done);
        const reads = input.calls;
        const writes = output.calls;
        switch (case) {
            .valid, .prefix_with_suffix => try expectDone(try decoder.pumpNextMetaBlock(source, sink), frame_len, 5),
            .bad_padding => try t.expectError(error.CorruptFrame, decoder.pumpNextMetaBlock(source, sink)),
            .strict_with_suffix => try t.expectError(error.TrailingData, decoder.pumpNextMetaBlock(source, sink)),
        }
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, output.calls);
    }
}

noinline fn emptyAndFinalMetadata(comptime Decoder: type) !void {
    // RFC WBITS=16 followed by either the final-empty marker or a final
    // zero-length metadata block (upstream testdata empty.compressed.15).
    for ([_][]const u8{ "\x06", "\x1a" }) |wire| {
        var input: Input = .{ .bytes = wire };
        var scratch: [1]u8 = undefined;
        var output: Output = .{ .bytes = &.{} };
        var decoder = try init(Decoder, optionsAtOffsets(Decoder), &.{}, &scratch);
        defer decoder.deinit();
        const source = input.source(1);
        const sink = output.sink();
        if (wire[0] == 0x1a) try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .metadata, 8, 0, true);
        try expectDone(try decoder.pumpNextMetaBlock(source, sink), wire.len, 0);
        try t.expectEqual(@as(usize, 0), output.calls);
    }
}

noinline fn retryStoredOutput(comptime Decoder: type) !void {
    const fixture = Mixed.init();
    const wire = fixture.wire.slice();
    var history: [Mixed.plain.len]u8 = undefined;
    var scratch: [64]u8 = undefined;
    var decoded: [Mixed.plain.len]u8 = undefined;

    for ([_]usize{ 1, scratch.len }) |read_size| {
        var input: Input = .{ .bytes = wire };
        var output: Output = .{ .bytes = &decoded };
        var metadata: MetadataLog = .{};
        var options = optionsAtOffsets(Decoder);
        options.decode.max_output_len = 5;
        options.decode.max_total_output_len = 7;
        options.decode.expected_compressed_len = wire.len;
        options.decode.retry_output_limits = true;
        var decoder = try init(Decoder, options, &history, &scratch);
        defer decoder.deinit();
        decoder.setMetadataObserver(.{ .context = &metadata, .on_event = MetadataLog.event });
        const source = input.source(read_size);
        const sink = output.sink();

        try t.expectError(error.InvalidStreamState, decoder.retryOutputLimits(.{}));
        try t.expectError(error.OutputLimitExceeded, decoder.pump(source, sink));
        try t.expectEqualDeep(Decoder.OutputLimitFailure{
            .required_output_len = Mixed.plain.len,
            .required_total_output_len = Mixed.plain.len,
        }, decoder.outputLimitFailure().?);
        const paused = decoder.snapshot();
        const reads = input.calls;
        const writes = output.calls;
        // The stored block body starts three bytes before its end.
        try t.expectEqual(@as(u64, (fixture.stored_end / 8) - Mixed.tail.len), paused.input_read);
        try t.expectEqual(@as(u64, 5), paused.decoded_output);
        try t.expectEqual(@as(usize, 0), paused.pending_output);
        try t.expectEqualStrings("hello", decoded[0..output.position]);
        try t.expectEqualDeep(MetadataLog{ .starts = 2, .bytes = Mixed.tag.len }, metadata);
        try t.expectError(error.OutputLimitExceeded, decoder.retryOutputLimits(.{ .max_output_len = Mixed.plain.len }));
        try t.expectError(error.OutputLimitExceeded, decoder.retryOutputLimits(.{ .max_total_output_len = Mixed.plain.len }));
        try t.expectError(error.OutputLimitExceeded, decoder.pump(source, sink));
        try t.expectError(error.OutputLimitExceeded, decoder.pumpNextMetaBlock(source, sink));
        try t.expectEqualDeep(paused, decoder.snapshot());
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, output.calls);

        try decoder.retryOutputLimits(.{ .max_output_len = Mixed.plain.len, .max_total_output_len = Mixed.plain.len });
        try t.expectEqual(@as(?Decoder.OutputLimitFailure, null), decoder.outputLimitFailure());
        if (read_size == scratch.len) {
            output.writable_prefix = 6;
            try t.expectError(error.SinkWriteFailed, decoder.pumpNextMetaBlock(source, sink));
            try t.expectEqualStrings("helloX", decoded[0..output.position]);
            try t.expectEqual(@as(usize, 2), decoder.snapshot().pending_output);
            try t.expectError(error.InvalidStreamState, decoder.pump(source, sink));
            output.writable_prefix = null;
        }
        try expectBlock(try decoder.pumpNextMetaBlock(source, sink), .uncompressed, fixture.stored_end, Mixed.plain.len, false);
        try expectDone(try decoder.pumpNextMetaBlock(source, sink), wire.len, Mixed.plain.len);
        try t.expectEqualStrings(Mixed.plain, &decoded);
        try t.expectEqualDeep(MetadataLog{ .starts = 2, .bytes = Mixed.tag.len }, metadata);
        try t.expectEqual(if (read_size == 1) wire.len else 1, input.calls);
    }
}

noinline fn retryDependentOutput(comptime B: type, comptime Decoder: type) !void {
    const second = try B.IncrementalTestSupport.encodeCompressedCopiesAcrossMetaBlocks(t.allocator);
    defer t.allocator.free(second);
    const first = Wire.hello(true);
    const frame_len = first.slice().len;
    const wire = try std.mem.concat(t.allocator, u8, &.{ first.slice(), second });
    defer t.allocator.free(wire);
    var input: Input = .{ .bytes = wire };
    var history: [5]u8 = undefined;
    var scratch: [64]u8 = undefined;
    var decoded: [10]u8 = undefined;
    var output: Output = .{ .bytes = &decoded };
    var options = optionsAtOffsets(Decoder);
    options.decode.max_total_output_len = 8;
    var decoder = try init(Decoder, options, &history, &scratch);
    defer decoder.deinit();
    const source = input.source(scratch.len);
    const sink = output.sink();

    try expectResult(try decoder.pump(source, sink), frame_len, 5);
    try decoder.nextStream(.{ .retry_output_limits = true, .max_output_len = 5 });
    try t.expectError(error.OutputLimitExceeded, decoder.pump(source, sink));
    const paused = decoder.snapshot();
    try t.expectEqualDeep(Decoder.OutputLimitFailure{ .required_output_len = 5, .required_total_output_len = 10 }, decoder.outputLimitFailure().?);
    try t.expectEqual(@as(u64, 3), paused.output_written);
    try t.expectEqualStrings("helloaaa", decoded[0..output.position]);
    try decoder.retryOutputLimits(.{ .max_total_output_len = 10 });
    const done = try decoder.pump(source, sink);
    try t.expectEqual(@as(u64, second.len), done.input_read);
    try t.expectEqual(input_base + wire.len, done.next_input_offset);
    try t.expectEqual(@as(u64, 5), done.output_written);
    try t.expectEqual(output_base + decoded.len, done.next_output_offset);
    try t.expectEqualStrings("helloaaaaa", &decoded);
    try t.expectEqual(@as(usize, 1), input.calls);
}

noinline fn retryIncrementalOutput(comptime Decoder: type) !void {
    const fixture = Mixed.init();
    const wire = fixture.wire.slice();
    const Storage = @typeInfo(@TypeOf(Decoder.initWithOptions)).@"fn".params[0].type.?;
    var history: [Mixed.plain.len]u8 = undefined;
    var decoded: [Mixed.plain.len]u8 = undefined;
    const storage = if (Storage == std.mem.Allocator) t.allocator else &history;
    var decoder = Decoder.initWithOptions(storage, .{ .retry_output_limits = true, .max_output_len = 0, .expected_output_len = Mixed.plain.len });
    defer if (Storage == std.mem.Allocator) decoder.deinit();

    try t.expectError(error.OutputLimitExceeded, decoder.step(wire, &decoded));
    try t.expectEqualDeep(Decoder.OutputLimitFailure{
        .required_output_len = Mixed.plain.len,
        .required_total_output_len = Mixed.plain.len,
    }, decoder.outputLimitFailure().?);
    try t.expectEqualDeep(core.Progress{}, decoder.diagnostics().last_step_progress);
    try t.expectError(error.OutputLimitExceeded, decoder.finish());
    try decoder.retryOutputLimits(.{ .max_output_len = Mixed.plain.len });
    const result = try decoder.step(wire, &decoded);
    try t.expectEqual(.done, result.status);
    try t.expectEqual(wire.len, result.progress.input_read);
    try t.expectEqual(decoded.len, result.progress.output_written);
    try t.expectEqualStrings(Mixed.plain, &decoded);

    try resetWithOptions(&decoder, .{ .retry_output_limits = true, .max_output_len = 5 });
    try t.expectError(error.OutputLimitExceeded, decoder.step(wire, &decoded));
    const progress = decoder.diagnostics().last_step_progress.?;
    try t.expectEqual(@as(usize, 5), progress.output_written);
    try t.expectEqualStrings("hello", decoded[0..progress.output_written]);
    try t.expectError(error.OutputLimitExceeded, decoder.step(wire[progress.input_read..], decoded[progress.output_written..]));
    try t.expectEqualDeep(core.Progress{}, decoder.diagnostics().last_step_progress);
    try decoder.retryOutputLimits(.{ .max_output_len = Mixed.plain.len });
    const resumed = try decoder.step(wire[progress.input_read..], decoded[progress.output_written..]);
    try t.expectEqual(.done, resumed.status);
    try t.expectEqual(wire.len, progress.input_read + resumed.progress.input_read);
    try t.expectEqual(decoded.len, progress.output_written + resumed.progress.output_written);
    try t.expectEqualStrings(Mixed.plain, &decoded);

    // A compressed-input cap still has the same error code and remains fatal.
    try resetWithOptions(&decoder, .{ .retry_output_limits = true, .max_compressed_len = 2 });
    try t.expectError(error.OutputLimitExceeded, decoder.step(wire, &decoded));
    try t.expectEqual(@as(?Decoder.OutputLimitFailure, null), decoder.outputLimitFailure());
    try t.expectError(error.InvalidStreamState, decoder.retryOutputLimits(.{ .max_output_len = Mixed.plain.len }));

    try resetWithOptions(&decoder, .{ .max_output_len = 5 });
    try t.expectError(error.OutputLimitExceeded, decoder.step(wire, &decoded));
    try t.expectEqual(@as(?Decoder.OutputLimitFailure, null), decoder.outputLimitFailure());
}

fn resetWithOptions(decoder: anytype, options: @TypeOf(decoder.*).Options) !void {
    if (@typeInfo(@TypeOf(decoder.resetWithOptions(options))) == .error_union)
        try decoder.resetWithOptions(options)
    else
        decoder.resetWithOptions(options);
}
