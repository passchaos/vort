const std = @import("std");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const Status = @import("../../core.zig").StepResult.Status;
const t = std.testing;

const Format = enum { raw, zlib, gzip };
const input_base: u64 = (1 << 63) - 5;
const output_base: u64 = (1 << 63) + 23;
const dictionary = "parameter changes retain the preset dictionary and match history";

const Input = struct {
    bytes: []const u8,
    calls: usize = 0,
    fail: bool = false,

    fn source(self: *Input) Source {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = 7 };
    }

    fn readAt(context: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (self.fail or offset < input_base) return error.SourceReadFailed;
        const start = std.math.cast(usize, offset - input_base) orelse return error.SourceReadFailed;
        if (start >= self.bytes.len or output.len > self.bytes.len - start) return error.SourceReadFailed;
        const len = @min(3, output.len);
        @memcpy(output[0..len], self.bytes[start..][0..len]);
        return len;
    }
};

const Output = struct {
    bytes: [1024]u8 = undefined,
    position: usize = 0,
    calls: usize = 0,
    short_writes: usize = 0,
    length: ?u64 = null,
    fault: ?struct { offset: usize, zero: bool = false } = null,

    fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 7 };
    }

    fn writeAt(context: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(context));
        self.calls += 1;
        if (offset != output_base + self.position or bytes.len == 0 or bytes.len > 7 or self.position == self.bytes.len)
            return error.SinkWriteFailed;
        if (self.fault) |fault| {
            if (fault.offset == self.position) {
                self.fault = null;
                return if (fault.zero) 0 else error.SinkWriteFailed;
            }
        }
        if (bytes.len > 1) self.short_writes += 1;
        self.bytes[self.position] = bytes[0];
        self.position += 1;
        return 1;
    }

    fn setLen(context: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(context));
        self.length = length;
    }

    fn written(self: *const Output) []const u8 {
        return self.bytes[0..self.position];
    }
};

fn optionsFor(comptime D: type, comptime Native: type, comptime format: Format) Native.Options {
    const raw: D.RawDeflateIncrementalBestEncoder.Options = .{ .block_len = 512 };
    return switch (format) {
        .raw => raw,
        .zlib => .{ .raw = raw, .window_bits = 9 },
        .gzip => .{ .raw = raw, .header = .{ .filename = "params.gz", .header_crc = true, .mtime = 100 } },
    };
}

fn expectParams(snapshot: anytype, active: @TypeOf(snapshot.active_params), pending: @TypeOf(snapshot.pending_params)) !void {
    try t.expectEqual(active, snapshot.active_params);
    try t.expectEqual(pending, snapshot.pending_params);
}

fn copySteps(encoder: anytype, wire: *std.ArrayList(u8), input: []const u8, end: Status) !void {
    var scratch: [5]u8 = undefined;
    var remaining = input;
    while (true) {
        const step = try encoder.step(remaining, &scratch);
        remaining = remaining[step.progress.input_read..];
        try wire.appendSlice(t.allocator, scratch[0..step.progress.output_written]);
        if (step.status == end) {
            try t.expectEqual(@as(usize, 0), remaining.len);
            return;
        }
        try t.expectEqual(.need_output, step.status);
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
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

fn expectFinished(encoder: anytype, result: anytype, total_input: u64, stream_input: u64, stream_count: u64, output: *const Output) !void {
    const snapshot = encoder.snapshot();
    try t.expect(snapshot.done);
    try t.expectEqual(total_input, result.input_read);
    try t.expectEqual(total_input, snapshot.input_read);
    try t.expectEqual(stream_input, snapshot.stream_input);
    try t.expectEqual(stream_count, result.stream_count);
    try t.expectEqual(stream_count, snapshot.stream_count);
    try t.expectEqual(@as(u64, output.position), result.output_written);
    try t.expectEqual(result.output_written, snapshot.encoded_output);
    try t.expectEqual(result.output_written, snapshot.output_written);
    try t.expectEqual(output_base + output.position, result.next_output_offset);
    try t.expectEqual(@as(usize, 0), snapshot.buffered_input);
    try t.expectEqual(@as(usize, 0), snapshot.pending_output);
    try t.expectEqual(@as(?u64, null), output.length);
}

noinline fn mixedControls(comptime D: type, comptime Encoder: type, comptime Native: type, comptime format: Format) !void {
    const first = dictionary ++ " / 0123456789 / retained prefix and history";
    const second = "retained prefix and history / 0123456789 / " ** 3;
    const third = "stored bytes after a native parameter boundary";
    const next = "independent stream starts with caller-supplied compression";
    const plain = first ++ second ++ third;
    const preset = if (format == .gzip) "" else dictionary;
    const options = optionsFor(D, Native, format);
    const fast: D.DeflateParams = .{ .level = 1 };
    const faster_chain: D.DeflateParams = .{ .level = 3 };
    const fixed: D.DeflateParams = .{ .level = 3, .strategy = .fixed };
    const stored: D.DeflateParams = .{ .level = 0 };
    var input: Input = .{ .bytes = plain ++ next };
    var output: Output = .{};
    var scratch: [9]u8 = undefined;
    const source = input.source();
    const sink = output.sink();
    var encoder = try Encoder.init(t.allocator, .{
        .encode = options,
        .expected_input_len = plain.len,
        .dictionary = preset,
        .output_offset = output_base,
    }, &scratch);
    defer encoder.deinit();
    var native = if (format == .gzip)
        Native.initExactSize(t.allocator, options, plain.len)
    else
        Native.initExactSizeWithDictionary(t.allocator, options, plain.len, preset);
    defer native.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(t.allocator);

    try expectParams(encoder.snapshot(), null, null);
    for ([_]D.DeflateParams{ stored, fast }) |params| {
        try encoder.setParams(params, sink);
        try native.requestParams(params);
        try expectParams(encoder.snapshot(), params, null);
    }
    try t.expectEqual(@as(usize, 0), output.calls);

    const first_range: Encoder.InputRange = .{ .offset = input_base, .len = first.len };
    input.fail = true;
    try t.expectError(error.SourceReadFailed, encoder.writeSource(source, first_range, sink));
    const reading = encoder.snapshot();
    try t.expectError(error.InvalidStreamState, encoder.setParams(stored, sink));
    try t.expectEqual(reading, encoder.snapshot());
    try t.expectEqual(@as(usize, 0), output.calls);
    input.fail = false;
    try encoder.writeSource(source, first_range, sink);
    try copySteps(&native, &wire, first, .need_input);
    try t.expectEqualSlices(u8, wire.items, output.written());

    const before_compatible = encoder.snapshot();
    const calls_before_compatible = output.calls;
    try encoder.setParams(faster_chain, sink);
    try native.requestParams(faster_chain);
    try encoder.setParams(faster_chain, sink);
    try t.expectEqual(calls_before_compatible, output.calls);
    var compatible = before_compatible;
    compatible.active_params = faster_chain;
    try t.expectEqual(compatible, encoder.snapshot());
    try t.expectError(error.InvalidCompressionLevel, encoder.setParams(.{ .level = 10 }, sink));
    try t.expectEqual(compatible, encoder.snapshot());
    try t.expectEqual(calls_before_compatible, output.calls);

    // A strategy change within the same family must deliver the old block.
    output.fault = .{ .offset = output.position + 2 };
    try t.expectError(error.SinkWriteFailed, encoder.setParams(fixed, sink));
    const paused = encoder.snapshot();
    try expectParams(paused, faster_chain, fixed);
    try t.expect(paused.pending_output > 0 and !paused.done);
    try t.expectEqual(@as(u64, first.len), paused.input_read);
    try t.expectEqual(@as(u64, first.len), paused.stream_input);
    try t.expectEqual(compatible.output_written + 2, paused.output_written);
    try t.expectEqual(@as(u64, output.position), paused.output_written);
    try t.expect(paused.encoded_output > paused.output_written);
    try t.expectEqual(@as(u64, 0), paused.stream_count);
    try t.expect(output.short_writes > 0);

    const reads = input.calls;
    const writes = output.calls;
    const second_range: Encoder.InputRange = .{ .offset = input_base + first.len, .len = second.len };
    try t.expectError(error.InvalidStreamState, encoder.setParams(faster_chain, sink));
    try t.expectError(error.InvalidStreamState, encoder.setParams(stored, sink));
    try t.expectError(error.InvalidStreamState, encoder.flush(sink));
    try t.expectError(error.InvalidStreamState, encoder.fullFlush(sink));
    try t.expectError(error.InvalidStreamState, encoder.writeSource(source, second_range, sink));
    try t.expectError(error.InvalidStreamState, encoder.finish(sink));
    try t.expectError(error.InvalidStreamState, encoder.nextStream(options, next.len, ""));
    try t.expectEqual(paused, encoder.snapshot());
    try t.expectEqual(reads, input.calls);
    try t.expectEqual(writes, output.calls);

    output.fault = .{ .offset = output.position, .zero = true };
    try t.expectError(error.SinkWriteFailed, encoder.setParams(fixed, sink));
    try t.expectEqual(paused, encoder.snapshot());
    try encoder.setParams(fixed, sink);
    try expectParams(encoder.snapshot(), fixed, null);
    try t.expectEqual(@as(usize, 0), encoder.snapshot().pending_output);
    try t.expectEqual(reads, input.calls);
    try native.requestParams(fixed);
    try copySteps(&native, &wire, "", .need_input);
    try t.expectEqualSlices(u8, wire.items, output.written());

    try encoder.flushWithMode(.partial, sink);
    native.partialFlush();
    try copySteps(&native, &wire, "", .need_input);
    try encoder.writeSource(source, second_range, sink);
    try copySteps(&native, &wire, second, .need_input);
    try encoder.setParams(stored, sink);
    try native.requestParams(stored);
    try copySteps(&native, &wire, "", .need_input);
    try expectParams(encoder.snapshot(), stored, null);
    try t.expectEqualSlices(u8, wire.items, output.written());

    try encoder.writeSource(source, .{ .offset = input_base + first.len + second.len, .len = third.len }, sink);
    try copySteps(&native, &wire, third, .need_input);
    try encoder.fullFlush(sink);
    native.fullFlush();
    try copySteps(&native, &wire, "", .need_input);
    native.finish();
    try copySteps(&native, &wire, "", .done);
    const completed = try encoder.finish(sink);
    try expectFinished(&encoder, completed, plain.len, plain.len, 1, &output);
    try expectParams(encoder.snapshot(), stored, null);
    try t.expectError(error.InvalidStreamState, encoder.setParams(fast, sink));
    try t.expectEqualSlices(u8, wire.items, output.written());
    try verify(D, format, output.written(), plain, preset);

    const first_wire_len = output.position;
    try encoder.nextStream(options, next.len, "");
    try expectParams(encoder.snapshot(), null, null);
    try encoder.writeSource(source, .{ .offset = input_base + plain.len }, sink);
    output.fault = .{ .offset = output.position };
    try t.expectError(error.SinkWriteFailed, encoder.setParams(fast, sink));
    try expectParams(encoder.snapshot(), null, fast);
    try encoder.setParams(fast, sink);
    try expectParams(encoder.snapshot(), fast, null);
    const reused = try encoder.finish(sink);
    try expectFinished(&encoder, reused, plain.len + next.len, next.len, 2, &output);
    try verify(D, format, output.written()[first_wire_len..], next, "");
}

pub fn contracts(comptime D: type) !void {
    inline for (.{
        .{ .raw, D.RawDeflateSourceEncoder, D.RawDeflateIncrementalBestEncoder },
        .{ .zlib, D.ZlibSourceEncoder, D.ZlibIncrementalBestEncoder },
        .{ .gzip, D.GzipSourceEncoder, D.GzipIncrementalBestEncoder },
    }) |item| {
        try mixedControls(D, item[1], item[2], item[0]);
    }

    var scratch: [7]u8 = undefined;
    var output: Output = .{};
    var zlib = try D.ZlibSourceEncoder.init(t.allocator, .{ .encode = .{ .window_bits = 8 } }, &scratch);
    defer zlib.deinit();
    const before = zlib.snapshot();
    try t.expectError(error.InvalidZlibWindow, zlib.setParams(.{ .level = 1 }, output.sink()));
    try t.expectEqual(before, zlib.snapshot());
    try t.expectEqual(@as(usize, 0), output.calls);
}
