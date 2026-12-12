//! Compare callback-produced skippable frames and their mixed streams with libzstd.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libzstd_runtime.zig").Runtime;
const Encoder = vort.ZstdSourceEncoder;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;

const input_base: u64 = 0x1_0000_0071;
const output_base: u64 = 0x2_0000_0173;
const header_len = 8;
const first_plain = "first checksummed Zstd data frame\n" ** 7;
const second_plain = "second Zstd data frame with unknown content size\n" ** 7;
const leading = Skip{ .id = 0, .payload = "\x28\xb5\x2f\xfd\x00leading metadata spanning multiple reads\x00\xff" };
const middle = Skip{ .id = 9, .payload = "" };
const trailing = Skip{ .id = 15, .payload = "\x50\x2a\x4d\x18trailing metadata\x00\x80" };
const total_skip_bytes = leading.payload.len + trailing.payload.len;

const Skip = struct { id: u4, payload: []const u8 };
const Boundary = struct { end: usize, skip: ?Skip = null };

const Source = struct {
    bytes: []const u8,
    sink: *const Sink,
    read_after: usize = 0,
    suffix_len: usize = 0,
    pos: usize = 0,
    calls: usize = 0,
    short_reads: usize = 0,
    fail_at: ?usize = null,

    const max_request = 7;

    fn view(self: *Source) vort.ByteSource {
        return .{
            .context = self,
            .len = input_base + self.bytes.len + self.suffix_len,
            .read_at = readAt,
            .max_read_size = max_request,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (output.len == 0 or offset != input_base + self.pos or self.sink.pos < self.read_after or
            output.len > @min(max_request, self.bytes.len - self.pos)) return error.SourceReadFailed;
        var amount = @min(output.len, 3);
        if (self.fail_at) |stop| {
            if (self.pos == stop) {
                self.fail_at = null;
                return error.SourceReadFailed;
            }
            amount = @min(amount, stop - self.pos);
        }
        if (amount < output.len) self.short_reads += 1;
        const end = self.pos + amount;
        @memcpy(output[0..amount], self.bytes[self.pos..end]);
        self.pos = end;
        return amount;
    }
};

const Sink = struct {
    bytes: []u8,
    pos: usize = 0,
    calls: usize = 0,
    short_writes: usize = 0,
    finish_calls: usize = 0,
    fail_at: ?usize = null,

    const max_request = 5;

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = max_request };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (input.len == 0 or offset != output_base + self.pos or
            input.len > @min(max_request, self.bytes.len - self.pos)) return error.SinkWriteFailed;
        var amount = @min(input.len, 2);
        if (self.fail_at) |stop| {
            if (self.pos == stop) {
                self.fail_at = null;
                return error.SinkWriteFailed;
            }
            amount = @min(amount, stop - self.pos);
        }
        if (amount < input.len) self.short_writes += 1;
        const end = self.pos + amount;
        @memcpy(self.bytes[self.pos..end], input[0..amount]);
        self.pos = end;
        return amount;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.finish_calls += 1;
    }
};

const Reference = struct {
    const Write = *const fn ([*]u8, usize, [*]const u8, usize, c_uint) callconv(.c) usize;
    const Read = *const fn ([*]u8, usize, *c_uint, [*]const u8, usize) callconv(.c) usize;
    const FrameSize = *const fn ([*]const u8, usize) callconv(.c) usize;
    const max_payload_len = @max(leading.payload.len, trailing.payload.len);

    runtime: *Runtime,
    write: Write,
    read: Read,
    frame_size: FrameSize,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .write = runtime.library.lookup(Write, "ZSTD_writeSkippableFrame") orelse return error.ReferenceUnavailable,
            .read = runtime.library.lookup(Read, "ZSTD_readSkippableFrame") orelse return error.ReferenceUnavailable,
            .frame_size = runtime.library.lookup(FrameSize, "ZSTD_findFrameCompressedSize") orelse return error.ReferenceUnavailable,
        };
    }

    fn verifySkip(self: Reference, frame: []const u8, skip: Skip) !void {
        var expected: [header_len + max_payload_len]u8 = undefined;
        const written = self.write(&expected, expected.len, skip.payload.ptr, skip.payload.len, skip.id);
        if (self.runtime.is_error(written) != 0) return error.ReferenceEncodeFailed;
        try expectEqual(header_len + skip.payload.len, written);
        try expectEqualSlices(u8, expected[0..written], frame);

        var recovered: [max_payload_len]u8 = undefined;
        var id: c_uint = undefined;
        const read = self.read(&recovered, skip.payload.len, &id, frame.ptr, frame.len);
        if (self.runtime.is_error(read) != 0) return error.ReferenceDecodeFailed;
        try expectEqual(@as(c_uint, skip.id), id);
        try expectEqual(skip.payload.len, read);
        try expectEqualSlices(u8, skip.payload, recovered[0..read]);
    }

    fn verifyStream(self: Reference, wire: []const u8, boundaries: []const Boundary) !void {
        var start: usize = 0;
        for (boundaries) |boundary| {
            const tail = wire[start..];
            const frame_len = self.frame_size(tail.ptr, tail.len);
            if (self.runtime.is_error(frame_len) != 0) return error.ReferenceDecodeFailed;
            try expectEqual(boundary.end - start, frame_len);
            if (boundary.skip) |skip| try self.verifySkip(tail[0..frame_len], skip);
            start = boundary.end;
        }
        try expectEqual(wire.len, start);

        const plain = first_plain ++ second_plain;
        var output: [plain.len]u8 = undefined;
        const len = self.runtime.decompress(&output, output.len, wire.ptr, wire.len);
        if (self.runtime.is_error(len) != 0) return error.ReferenceDecodeFailed;
        try expectEqual(plain.len, len);
        try expectEqualSlices(u8, plain, &output);
    }
};

fn expectUnacknowledged(encoder: *const Encoder, sink: *const Sink) !void {
    const snapshot = encoder.snapshot();
    try expectEqual(sink.pos, snapshot.output_written);
    try expectEqual(0, snapshot.input_read);
    try expectEqual(0, snapshot.frame_input);
    try expectEqual(0, snapshot.frame_count);
    try expectEqual(0, snapshot.skippable_frames);
    try expectEqual(0, snapshot.skippable_bytes);
}

fn writeLeading(encoder: *Encoder, sink: *Sink) !void {
    const read_fault = 11;
    var source: Source = .{
        .bytes = leading.payload,
        .sink = sink,
        .read_after = header_len,
        .suffix_len = 4,
        .fail_at = read_fault,
    };
    const range: Encoder.InputRange = .{ .offset = input_base, .len = leading.payload.len };
    const byte_source = source.view();
    const byte_sink = sink.view();

    sink.fail_at = 3;
    try expectError(error.SinkWriteFailed, encoder.writeSkippableSource(leading.id, byte_source, range, byte_sink));
    try expectEqual(3, sink.pos);
    try expectEqual(0, source.calls);
    try expectUnacknowledged(encoder, sink);

    const calls = sink.calls;
    try expectError(error.InvalidStreamState, encoder.writeSkippableSource(1, byte_source, range, byte_sink));
    try expectError(error.InvalidStreamState, encoder.writeSkippableSource(leading.id, byte_source, .{ .offset = input_base }, byte_sink));
    try expectEqual(calls, sink.calls);
    try expectEqual(0, source.calls);
    try expectUnacknowledged(encoder, sink);

    try expectError(error.SourceReadFailed, encoder.writeSkippableSource(leading.id, byte_source, range, byte_sink));
    try expectEqual(read_fault, source.pos);
    try expectEqual(header_len + read_fault, sink.pos);
    try expectUnacknowledged(encoder, sink);

    const frame_end = header_len + leading.payload.len;
    sink.fail_at = frame_end - 1;
    try expectError(error.SinkWriteFailed, encoder.writeSkippableSource(leading.id, byte_source, range, byte_sink));
    try expectEqual(frame_end - 1, sink.pos);
    try expectEqual(leading.payload.len, source.pos);
    try expectUnacknowledged(encoder, sink);

    const reads = source.calls;
    try encoder.writeSkippableSource(leading.id, byte_source, range, byte_sink);
    try expectEqual(frame_end, sink.pos);
    try expectEqual(reads, source.calls);
    try expect(source.short_reads > 0 and sink.short_writes > 0);
    const snapshot = encoder.snapshot();
    try expectEqual(0, snapshot.input_read);
    try expectEqual(0, snapshot.frame_count);
    try expectEqual(1, snapshot.skippable_frames);
    try expectEqual(leading.payload.len, snapshot.skippable_bytes);
}

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, runtime: *Runtime) !void {
    const reference = try Reference.init(runtime);
    var wire: [first_plain.len + second_plain.len + total_skip_bytes + 256]u8 = undefined;
    var scratch: [11]u8 = undefined;
    var sink: Sink = .{ .bytes = &wire };
    const byte_sink = sink.view();
    const first_options: vort.zstd.NativeFrameOptions = .{
        .include_content_size = true,
        .content_checksum = true,
        .window_log = 14,
    };
    var encoder = try Encoder.init(allocator, .{
        .encode = first_options,
        .expected_input_len = first_plain.len,
        .output_offset = output_base,
        .max_output_len = wire.len,
        .max_skippable_frames = 3,
        .max_skippable_bytes = total_skip_bytes,
    }, &scratch);
    defer encoder.deinit();

    try writeLeading(&encoder, &sink);
    const leading_end = sink.pos;
    var first_source: Source = .{ .bytes = first_plain, .sink = &sink };
    try encoder.writeSource(first_source.view(), .{ .offset = input_base }, byte_sink);
    const first = try encoder.finish(byte_sink);
    const first_end = sink.pos;
    try expectEqual(first_plain.len, first.input_read);
    try expectEqual(1, first.frame_count);
    try expectEqual(1, first.skippable_frames);
    try expectEqual(leading.payload.len, first.skippable_bytes);

    var second_options = first_options;
    second_options.include_content_size = false;
    second_options.content_checksum = false;
    try encoder.nextFrame(second_options, null, null);
    var middle_source: Source = .{ .bytes = middle.payload, .sink = &sink };
    try encoder.writeSkippableSource(middle.id, middle_source.view(), .{ .offset = input_base, .len = 0 }, byte_sink);
    try expectEqual(0, middle_source.calls);
    const middle_end = sink.pos;

    var second_source: Source = .{ .bytes = second_plain, .sink = &sink };
    try encoder.writeSource(second_source.view(), .{ .offset = input_base }, byte_sink);
    const second = try encoder.finish(byte_sink);
    const second_end = sink.pos;
    try expectEqual(first_plain.len + second_plain.len, second.input_read);
    try expectEqual(2, second.frame_count);
    try expectEqual(2, second.skippable_frames);
    try expectEqual(leading.payload.len, second.skippable_bytes);

    var trailing_source: Source = .{ .bytes = trailing.payload, .sink = &sink, .read_after = second_end + header_len };
    try encoder.writeSkippableSource(trailing.id, trailing_source.view(), .{ .offset = input_base }, byte_sink);
    const calls = sink.calls;
    try expectEqual(Encoder.Result{
        .input_read = second.input_read,
        .output_written = sink.pos,
        .next_output_offset = output_base + sink.pos,
        .frame_count = second.frame_count,
        .skippable_frames = 3,
        .skippable_bytes = total_skip_bytes,
    }, try encoder.finish(byte_sink));
    try expectEqual(calls, sink.calls);
    try expectEqual(0, sink.finish_calls);

    const first_header = try vort.zstd.inspectNativeFrameHeader(wire[leading_end..first_end]);
    const second_header = try vort.zstd.inspectNativeFrameHeader(wire[middle_end..second_end]);
    try expectEqual(@as(?u64, first_plain.len), first_header.content_size);
    try expect(first_header.has_checksum);
    try expectEqual(@as(?u64, null), second_header.content_size);
    try expect(!second_header.has_checksum);
    const boundaries = [_]Boundary{
        .{ .end = leading_end, .skip = leading },
        .{ .end = first_end },
        .{ .end = middle_end, .skip = middle },
        .{ .end = second_end },
        .{ .end = sink.pos, .skip = trailing },
    };
    try reference.verifyStream(wire[0..sink.pos], &boundaries);
    try writer.print("producer=vort-source-skippable-encoder data_frames=2 skippable_frames=3 skippable_bytes={d} wire={d} frame_boundaries={d} source_retries=1 sink_retries=2 status=ok\n", .{
        total_skip_bytes, sink.pos, boundaries.len,
    });
}
