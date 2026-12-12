const std = @import("std");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Status = @import("../../core.zig").StepResult.Status;
const t = std.testing;

// The input callback crosses 2^63 and the output starts above it.
const input_base: u64 = (1 << 63) - 11;
const output_base: u64 = (1 << 63) + 891;
const dictionary = "the stable dictionary holds repeated Deflate callback payload";

const Fault = struct {
    at: usize,
    mode: Mode,

    const Mode = enum { fail, zero, excessive };
};

const Input = struct {
    bytes: []const u8,
    end: ?usize = null,
    fault: ?Fault = null,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = 7 };
    }

    fn readAt(context: *anyopaque, offset: u64, destination: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, destination.len);
        const end = self.end orelse self.bytes.len;
        if (offset != input_base + self.position or destination.len == 0 or self.position > end or destination.len > end - self.position)
            return error.SourceReadFailed;
        var len = @min(destination.len, 3);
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
    fault: ?Fault = null,
    guard: ?struct { source: *const Input, calls: usize, end: usize } = null,
    position: usize = 0,
    calls: usize = 0,
    max_request: usize = 0,
    committed_len: ?u64 = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 11 };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        self.max_request = @max(self.max_request, bytes.len);
        if (offset != self.base + self.position or bytes.len == 0 or bytes.len > self.bytes.len - self.position)
            return error.SinkWriteFailed;
        if (self.guard) |guard| {
            if (guard.calls != guard.source.calls) return error.SinkWriteFailed;
        }
        var len = @min(bytes.len, 2);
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
        if (self.guard) |guard| {
            if (self.position >= guard.end) self.guard = null;
        }
        return len;
    }

    fn setLen(context: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(context));
        self.committed_len = length;
    }

    fn written(self: *const Output) []const u8 {
        return self.bytes[0..self.position];
    }
};

const Format = enum { raw, zlib, gzip };

fn inputOptions(comptime E: type, comptime D: type, comptime format: Format, block_len: usize) !E.Options {
    const raw: D.RawDeflateIncrementalBestEncoder.Options = .{
        .block_len = block_len,
        .compression = try D.optionsForZlibLevel(1),
    };
    return switch (format) {
        .raw => raw,
        .zlib => .{ .raw = raw, .window_bits = 9 },
        .gzip => .{ .raw = raw, .header = .{
            .filename = "callbacks.gz",
            .comment = "positioned output",
            .extra = &.{ 'C', 'B', 0, 0 },
            .header_crc = true,
            .mtime = 31415,
        } },
    };
}

fn dictionaryFor(comptime format: Format) []const u8 {
    return if (format == .gzip) "" else dictionary;
}

fn copiedEncoder(comptime E: type, comptime format: Format, options: E.Options, preset: []const u8) E {
    return if (format == .gzip) E.initWithOptions(t.allocator, options) else E.initWithDictionary(t.allocator, options, preset);
}

fn verify(comptime D: type, comptime format: Format, wire: []const u8, plain: []const u8, preset: []const u8) !void {
    const decoded = switch (format) {
        .raw => try D.decodeRawAutoAllocWithDictionary(t.allocator, wire, preset),
        .zlib => try D.decodeZlibAllocWithDictionary(t.allocator, wire, preset),
        .gzip => try D.decodeGzipAlloc(t.allocator, wire),
    };
    defer t.allocator.free(decoded);
    try t.expectEqualSlices(u8, plain, decoded);
}

fn copySteps(encoder: anytype, wire: *std.ArrayList(u8), input: []const u8, end: Status) !void {
    var output: [5]u8 = undefined;
    var remaining = input;
    while (true) {
        const step = try encoder.step(remaining, &output);
        remaining = remaining[step.progress.input_read..];
        try wire.appendSlice(t.allocator, output[0..step.progress.output_written]);
        if (step.status == end) {
            try t.expectEqual(@as(usize, 0), remaining.len);
            return;
        }
        try t.expectEqual(.need_output, step.status);
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
}

fn expectDone(encoder: anytype, result: anytype, total_input: u64, stream_input: u64, stream_count: u64, output: *const Output) !void {
    comptime for (.{ "input_read", "output_written", "next_output_offset", "stream_count" }) |field| {
        if (@FieldType(@TypeOf(result), field) != u64) @compileError("Deflate source results require u64 counters");
    };
    try t.expectEqual(total_input, result.input_read);
    try t.expectEqual(@as(u64, output.position), result.output_written);
    try t.expectEqual(output.base + output.position, result.next_output_offset);
    try t.expectEqual(stream_count, result.stream_count);
    const snapshot = encoder.snapshot();
    try t.expect(snapshot.done);
    try t.expectEqual(total_input, snapshot.input_read);
    try t.expectEqual(stream_input, snapshot.stream_input);
    try t.expectEqual(result.output_written, snapshot.encoded_output);
    try t.expectEqual(result.output_written, snapshot.output_written);
    try t.expectEqual(@as(usize, 0), snapshot.buffered_input);
    try t.expectEqual(@as(usize, 0), snapshot.pending_output);
    try t.expectEqual(stream_count, snapshot.stream_count);
    try t.expectEqual(@as(?u64, null), output.committed_len);
}

noinline fn flushAndWire(comptime D: type, comptime E: type, comptime Copy: type, comptime format: Format) !void {
    const part = "stable dictionary holds repeated Deflate callback payload ";
    const plain = part ** 5;
    const preset = dictionaryFor(format);
    const options = try inputOptions(Copy, D, format, 128);
    var scratch: [9]u8 = undefined;
    var storage: [1024]u8 = undefined;
    var input: Input = .{ .bytes = plain };
    var output: Output = .{ .bytes = &storage };
    var encoder = try E.init(t.allocator, .{
        .encode = options,
        .expected_input_len = plain.len,
        .dictionary = preset,
        .output_offset = output_base,
    }, &scratch);
    defer encoder.deinit();
    var copy = copiedEncoder(Copy, format, options, preset);
    defer copy.deinit();
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(t.allocator);

    const source = input.source();
    const sink = output.sink();
    inline for (.{ .block, .partial, .sync, .full }, 0..) |mode, index| {
        input.end = (index + 1) * part.len;
        try encoder.writeSource(source, .{ .offset = input_base + index * part.len, .len = part.len }, sink);
        try t.expectEqual(input.end.?, input.position);
        try copySteps(&copy, &expected, part, .need_input);

        output.fault = .{ .at = output.position + 1, .mode = .fail };
        try t.expectError(error.SinkWriteFailed, encoder.flushWithMode(mode, sink));
        const paused = encoder.snapshot();
        try t.expect(paused.pending_output > 0 and !paused.done);
        const writes = output.calls;
        try t.expectError(error.InvalidStreamState, encoder.finish(sink));
        try t.expectError(error.InvalidStreamState, encoder.flushWithMode(if (index == 0) .partial else .block, sink));
        try t.expectEqual(paused, encoder.snapshot());
        try t.expectEqual(writes, output.calls);
        if (index == 2) {
            try encoder.flush(sink);
            copy.flush();
        } else if (index == 3) {
            try encoder.fullFlush(sink);
            copy.fullFlush();
        } else {
            try encoder.flushWithMode(mode, sink);
            if (index == 0) copy.blockFlush() else copy.partialFlush();
        }
        try copySteps(&copy, &expected, "", .need_input);
        try t.expectEqualSlices(u8, expected.items, output.written());
    }

    input.end = null;
    try encoder.writeSource(source, .{ .offset = input_base + 4 * part.len }, sink);
    try copySteps(&copy, &expected, part, .need_input);
    output.fault = .{ .at = output.position + 1, .mode = .zero };
    try t.expectError(error.SinkWriteFailed, encoder.finish(sink));
    const finishing = encoder.snapshot();
    try t.expect(finishing.pending_output != 0 and !finishing.done);
    try t.expectError(error.InvalidStreamState, encoder.flush(sink));
    try t.expectError(error.InvalidStreamState, encoder.nextStream(options, null, preset));
    try t.expectEqual(finishing, encoder.snapshot());

    const done = try encoder.finish(sink);
    try expectDone(&encoder, done, plain.len, plain.len, 1, &output);
    const writes = output.calls;
    try t.expectEqual(done, try encoder.finish(sink));
    try t.expectEqual(writes, output.calls);
    copy.finish();
    try copySteps(&copy, &expected, "", .done);
    try t.expectEqualSlices(u8, expected.items, output.written());
    try verify(D, format, output.written(), plain, preset);
    try t.expectEqual(source.max_read_size, input.max_request);
    try t.expect(output.max_request > 2 and output.max_request <= sink.max_write_size);
    try sink.finish(done.next_output_offset);
    try t.expectEqual(@as(?u64, done.next_output_offset), output.committed_len);
}

noinline fn inputRetries(comptime D: type, comptime E: type, comptime format: Format) !void {
    const plain = "a source range survives interruptions and short positioned reads";
    for ([_]Fault.Mode{ .fail, .zero, .excessive }) |mode| {
        var scratch: [5]u8 = undefined;
        var storage: [512]u8 = undefined;
        var input: Input = .{ .bytes = plain, .fault = .{ .at = 7, .mode = mode } };
        var replacement: Input = .{ .bytes = plain };
        var output: Output = .{ .bytes = &storage };
        var encoder = try E.init(t.allocator, .{ .expected_input_len = plain.len, .output_offset = output_base }, &scratch);
        defer encoder.deinit();
        const source = input.source();
        const sink = output.sink();
        const range: E.InputRange = .{ .offset = input_base };
        const before = encoder.snapshot();

        try t.expectError(error.SizeMismatch, encoder.finish(sink));
        try t.expectError(error.TruncatedFrame, encoder.writeSource(source, .{ .offset = input_base + 1, .len = plain.len }, sink));
        try t.expectError(error.IntegerOverflow, encoder.writeSource(source, .{ .offset = std.math.maxInt(u64), .len = 1 }, sink));
        var larger = source;
        larger.len += 1;
        try t.expectError(error.SizeMismatch, encoder.writeSource(larger, range, sink));
        try t.expectEqual(before, encoder.snapshot());
        try t.expectEqual(@as(usize, 0), input.calls);
        try t.expectEqual(@as(usize, 0), output.calls);

        const err = if (mode == .zero) error.TruncatedFrame else error.SourceReadFailed;
        try t.expectError(err, encoder.writeSource(source, range, sink));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(usize, 7), input.position);
        try t.expectEqual(@as(u64, input.position), paused.input_read + paused.buffered_input);
        const reads = input.calls;
        const writes = output.calls;
        try t.expectError(error.InvalidStreamState, encoder.writeSource(replacement.source(), range, sink));
        try t.expectError(error.InvalidStreamState, encoder.writeSource(source, .{ .offset = input_base + 1 }, sink));
        try t.expectError(error.InvalidStreamState, encoder.fullFlush(sink));
        try t.expectError(error.InvalidStreamState, encoder.finish(sink));
        try t.expectEqual(paused, encoder.snapshot());
        try t.expectEqual(reads, input.calls);
        try t.expectEqual(writes, output.calls);
        try t.expectEqual(@as(usize, 0), replacement.calls);

        try encoder.writeSource(source, range, sink);
        try expectDone(&encoder, try encoder.finish(sink), plain.len, plain.len, 1, &output);
        try verify(D, format, output.written(), plain, "");
        try t.expectEqual(scratch.len, input.max_request);
    }
}

noinline fn sinkRetries(comptime D: type, comptime E: type, comptime Copy: type, comptime format: Format) !void {
    const plain = "drain pending output without refilling unread source scratch first";
    const options = try inputOptions(Copy, D, format, 17);
    for ([_]Fault.Mode{ .fail, .zero, .excessive }) |mode| {
        var scratch: [9]u8 = undefined;
        var storage: [512]u8 = undefined;
        var input: Input = .{ .bytes = plain };
        var output: Output = .{ .bytes = &storage, .fault = .{ .at = 1, .mode = mode } };
        var encoder = try E.init(t.allocator, .{ .encode = options, .output_offset = output_base }, &scratch);
        defer encoder.deinit();
        const source = input.source();
        const sink = output.sink();
        const range: E.InputRange = .{ .offset = input_base, .len = plain.len };
        try t.expectError(error.SinkWriteFailed, encoder.writeSource(source, range, sink));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(u64, 1), paused.output_written);
        try t.expect(paused.pending_output > 0);
        try t.expectEqual(@as(u64, input.position), paused.input_read + paused.buffered_input);
        try t.expect(input.position < plain.len);
        output.guard = .{ .source = &input, .calls = input.calls, .end = output.position + paused.pending_output };
        try encoder.writeSource(source, range, sink);
        try t.expect(output.guard == null);
        try expectDone(&encoder, try encoder.finish(sink), plain.len, plain.len, 1, &output);
        try verify(D, format, output.written(), plain, "");
    }
}

noinline fn aliasesAndInputLimit(comptime D: type, comptime E: type, comptime Copy: type, comptime format: Format) !void {
    var scratch: [16]u8 = @splat('x');
    const a = t.allocator;
    try t.expectError(error.OutputTooSmall, E.init(a, .{}, scratch[0..0]));
    try t.expectError(error.InvalidBlockPlan, E.init(a, .{ .dictionary = scratch[2..5] }, &scratch));
    if (format == .gzip) {
        try t.expectError(error.InvalidBlockPlan, E.init(a, .{ .dictionary = dictionary }, &scratch));
        try t.expectError(error.InvalidBlockPlan, E.init(a, .{ .encode = .{ .header = .{ .filename = scratch[2..5] } } }, &scratch));
    }
    var profile: D.EncodeMemoryProfile = .{};
    var options = try inputOptions(Copy, D, format, 64);
    const raw = if (format == .raw) &options else &options.raw;
    raw.compression.memory_profile = &profile;
    try t.expectError(error.InvalidBlockPlan, E.init(a, .{ .encode = options }, std.mem.asBytes(&profile)));
    try t.expectEqualDeep(D.EncodeMemoryProfile{}, profile);
    try t.expect(std.mem.allEqual(u8, &scratch, 'x'));

    const plain = "one byte over the native input limit";
    raw.max_input_len = plain.len - 1;
    var input: Input = .{ .bytes = plain };
    var output: Output = .{ .bytes = &.{} };
    {
        var encoder = try E.init(a, .{ .encode = options, .output_offset = output_base }, &scratch);
        defer encoder.deinit();
        try t.expectError(error.OutputLimitExceeded, encoder.writeSource(input.source(), .{ .offset = input_base }, output.sink()));
        try t.expectEqual(@as(usize, 0), input.calls);
        try t.expectEqual(@as(usize, 0), output.calls);
    }

    raw.max_input_len = plain.len;
    raw.compression.max_total_working_memory = 0;
    var capped = try E.init(a, .{ .encode = options, .output_offset = output_base }, &scratch);
    defer capped.deinit();
    try t.expectError(error.WorkingMemoryLimitExceeded, capped.writeSource(input.source(), .{ .offset = input_base }, output.sink()));
    const paused = capped.snapshot();
    try t.expectEqual(@as(u64, 0), paused.input_read);
    try t.expectEqual(input.position, paused.buffered_input);
    try t.expectEqual(@as(usize, 0), output.calls);
}

noinline fn continuation(comptime D: type, comptime E: type, comptime Copy: type, comptime format: Format) !void {
    const first_plain = "a first independent Deflate stream";
    const next_plain = "the stable dictionary holds repeated Deflate callback payload";
    const preset = dictionaryFor(format);
    const first_options = try inputOptions(Copy, D, format, 19);
    var next_options = try inputOptions(Copy, D, format, 25);
    if (format == .gzip) next_options.header.filename = "next.gz";
    if (format == .zlib) next_options.window_bits = 12;
    var copy = copiedEncoder(Copy, format, next_options, preset);
    defer copy.deinit();
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(t.allocator);
    try copySteps(&copy, &expected, next_plain, .need_input);
    copy.finish();
    try copySteps(&copy, &expected, "", .done);

    var scratch: [7]u8 = undefined;
    var storage: [512]u8 = undefined;
    var output: Output = .{ .bytes = &storage };
    const sink = output.sink();
    var input: Input = .{ .bytes = first_plain ++ next_plain, .end = first_plain.len };
    const source = input.source();
    var encoder = try E.init(t.allocator, .{ .encode = first_options, .output_offset = output_base }, &scratch);
    defer encoder.deinit();
    try t.expectError(error.InvalidStreamState, encoder.nextStream(next_options, next_plain.len, preset));
    try encoder.writeSource(source, .{ .offset = input_base, .len = first_plain.len }, sink);
    const first = try encoder.finish(sink);
    try expectDone(&encoder, first, first_plain.len, first_plain.len, 1, &output);
    try verify(D, format, output.written(), first_plain, "");
    const first_wire_len = output.position;

    const complete = encoder.snapshot();
    if (format == .gzip) {
        var alias = next_options;
        alias.header.filename = scratch[0..1];
        try t.expectError(error.InvalidBlockPlan, encoder.nextStream(alias, next_plain.len, ""));
    } else {
        try t.expectError(error.InvalidBlockPlan, encoder.nextStream(next_options, next_plain.len, scratch[0..1]));
    }
    try t.expectEqual(complete, encoder.snapshot());
    try encoder.nextStream(next_options, next_plain.len, preset);
    const started = encoder.snapshot();
    try t.expect(!started.done);
    try t.expectEqual(@as(u64, 0), started.stream_input);
    try t.expectEqual(@as(u64, 1), started.stream_count);
    try t.expectEqual(first.input_read, started.input_read);
    try t.expectEqual(first.output_written, started.output_written);
    input.end = null;
    try encoder.writeSource(source, .{ .offset = input_base + first_plain.len }, sink);
    const next = try encoder.finish(sink);
    try expectDone(&encoder, next, first_plain.len + next_plain.len, next_plain.len, 2, &output);
    const next_wire = output.written()[first_wire_len..];
    try t.expectEqualSlices(u8, expected.items, next_wire);
    try verify(D, format, next_wire, next_plain, preset);

    const next_end = output.position;
    try encoder.nextStream(first_options, null, "");
    const empty = try encoder.finish(sink);
    try expectDone(&encoder, empty, first_plain.len + next_plain.len, 0, 3, &output);
    try verify(D, format, output.written()[next_end..], "", "");
    if (format == .gzip) {
        const decoded = try D.decodeGzipConcatenatedAlloc(t.allocator, output.written());
        defer t.allocator.free(decoded);
        try t.expectEqualSlices(u8, first_plain ++ next_plain, decoded);
    }
}

noinline fn outputLimits(comptime E: type) !void {
    for ([_]u64{ output_base, std.math.maxInt(u64) - 1 }) |offset| {
        const cap: u64 = if (offset == output_base) 1 else std.math.maxInt(u64);
        const err = if (offset == output_base) error.OutputLimitExceeded else error.IntegerOverflow;
        var scratch: [1]u8 = undefined;
        var storage: [64]u8 = @splat(0xa5);
        var output: Output = .{ .bytes = &storage, .base = offset };
        var encoder = try E.init(t.allocator, .{
            .expected_input_len = 0,
            .output_offset = offset,
            .max_output_len = cap,
        }, &scratch);
        defer encoder.deinit();
        const sink = output.sink();
        try t.expectError(err, encoder.finish(sink));
        const paused = encoder.snapshot();
        try t.expectEqual(@as(u64, 1), paused.output_written);
        try t.expectEqual(@as(u64, 0), paused.stream_count);
        try t.expect(paused.pending_output > 0 and !paused.done);
        try t.expectEqual(@as(usize, 1), output.position);
        try t.expectEqual(@as(usize, 1), output.max_request);
        try t.expect(std.mem.allEqual(u8, storage[1..], 0xa5));
        try t.expectEqual(@as(?u64, null), output.committed_len);
        const writes = output.calls;
        try t.expectError(err, encoder.finish(sink));
        try t.expectEqual(paused, encoder.snapshot());
        try t.expectEqual(writes, output.calls);
    }
}

noinline fn borrowedWire(comptime D: type, comptime Copy: type, comptime format: Format) !void {
    const block_len = 8192;
    var plain: [block_len + 1]u8 = undefined;
    var random = std.Random.DefaultPrng.init(0x9712_a312);
    random.random().bytes(&plain);
    const options = try inputOptions(Copy, D, format, block_len);
    var encoder = Copy.initWithOptions(t.allocator, options);
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(t.allocator);
    if (format != .raw) {
        try t.expectEqual(.need_output, (try encoder.step("", &.{})).status);
        const header_len = encoder.pendingOutputLen();
        try t.expect(header_len > 0);
        const header = try encoder.takeOutput(0);
        try t.expectEqual(header_len, header.len);
        try wire.appendSlice(t.allocator, header);
    }
    const step = try encoder.step(&plain, &.{});
    try t.expectEqual(.need_output, step.status);
    try t.expectEqual(@as(usize, block_len), step.progress.input_read);
    try t.expectEqual(@as(usize, 0), step.progress.output_written);
    const raw_pending = encoder.pendingOutputLen();
    try t.expect(raw_pending >= block_len);
    if (format != .raw) {
        // A one-byte copied drain moves a batch into the wrapper while the
        // tail of the same block remains queued in raw.
        var copied_byte: [1]u8 = undefined;
        const copied = try encoder.step("", &copied_byte);
        try t.expectEqual(.need_output, copied.status);
        try t.expectEqual(@as(usize, 1), copied.progress.output_written);
        try wire.appendSlice(t.allocator, &copied_byte);
        try t.expectEqual(raw_pending - 1, encoder.pendingOutputLen());
    }
    const pending = encoder.pendingOutputLen();
    const one = try encoder.takeOutput(1);
    try t.expectEqual(@as(usize, 1), one.len);
    try wire.appendSlice(t.allocator, one);
    try t.expectEqual(pending - 1, encoder.pendingOutputLen());
    const first = try encoder.takeOutput(0);
    try t.expect(first.len > 0);
    const remaining = encoder.pendingOutputLen();
    try t.expectEqual(pending - 1 - first.len, remaining);
    try wire.appendSlice(t.allocator, first);
    if (format != .raw) {
        try t.expect(remaining > 0);
        const tail = try encoder.takeOutput(0);
        try t.expectEqual(remaining, tail.len);
        try wire.appendSlice(t.allocator, tail);
    }
    try t.expectEqual(@as(usize, 0), encoder.pendingOutputLen());
    try t.expectEqual(@as(usize, 0), (try encoder.takeOutput(0)).len);
    try t.expectEqual(@as(u64, wire.items.len), encoder.snapshot().output_written);

    try copySteps(&encoder, &wire, plain[block_len..], .need_input);
    encoder.finish();
    while (true) {
        const finished = try encoder.step("", &.{});
        if (finished.status == .done) break;
        try t.expectEqual(.need_output, finished.status);
        const bytes = try encoder.takeOutput(0);
        try t.expect(bytes.len > 0);
        try wire.appendSlice(t.allocator, bytes);
    }
    try t.expect(encoder.snapshot().done);
    try t.expectEqual(@as(u64, wire.items.len), encoder.snapshot().output_written);

    var copy = Copy.initWithOptions(t.allocator, options);
    defer copy.deinit();
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(t.allocator);
    try copySteps(&copy, &expected, &plain, .need_input);
    copy.finish();
    try copySteps(&copy, &expected, "", .done);
    try t.expectEqualSlices(u8, expected.items, wire.items);
    try verify(D, format, wire.items, &plain, "");
}

pub fn contracts(comptime D: type) !void {
    inline for (.{
        .{ .raw, D.RawDeflateSourceEncoder, D.RawDeflateIncrementalBestEncoder },
        .{ .zlib, D.ZlibSourceEncoder, D.ZlibIncrementalBestEncoder },
        .{ .gzip, D.GzipSourceEncoder, D.GzipIncrementalBestEncoder },
    }) |item| {
        try flushAndWire(D, item[1], item[2], item[0]);
        try inputRetries(D, item[1], item[0]);
        try sinkRetries(D, item[1], item[2], item[0]);
        try aliasesAndInputLimit(D, item[1], item[2], item[0]);
        try continuation(D, item[1], item[2], item[0]);
        try outputLimits(item[1]);
        try borrowedWire(D, item[2], item[0]);
    }
}
