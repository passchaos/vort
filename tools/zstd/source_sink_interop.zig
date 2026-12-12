//! Compare the source-to-sink Zstd decoder with libzstd's buffered stream decoder.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const reference_version = "1.6.0";
const block_len = 128 * 1024;
const input_base: u64 = 0x1_0000_0042;
const output_base: u64 = 0x2_0000_0031;
const head_plain = "first checksummed frame\n";
const tail_plain = "last checksummed frame\n";
const skippable_header_len = 8;
const skip_payload = "side metadata";
const skip = "\x55\x2a\x4d\x18\x0d\x00\x00\x00" ++ skip_payload;
const skip_empty = "\x5f\x2a\x4d\x18\x00\x00\x00\x00";
const skippable_read_fault = 5;
const long_frame_index = 2;
const fault_offsets = [_]usize{ head_plain.len + block_len + 2051, head_plain.len + block_len + 2234 };
const second_block_output_end = head_plain.len + 2 * block_len;

const Producer = enum {
    libzstd,
    vort,

    fn encode(self: Producer, runtime: Runtime, allocator: std.mem.Allocator, plain: []const u8, long_frame: bool) ![]const u8 {
        return switch (self) {
            .libzstd => runtime.encodeAdvancedAlloc(allocator, plain, .{
                .content_size = !long_frame,
                .checksum = true,
                .window_log = if (long_frame) 17 else null,
            }),
            .vort => zstd.encodeFrameWithLevelAndOptionsAlloc(allocator, plain, 3, .{
                .include_content_size = !long_frame,
                .content_checksum = true,
                .window_log = if (long_frame) 17 else null,
            }),
        };
    }
};

const Boundary = struct {
    input_end: usize,
    output_end: usize,
    skippable_payload_len: ?usize = null,
};

const Skippable = struct {
    frame_offset: u64,
    id: u4,
    payload: []const u8,
};

const Fixture = struct {
    wire: []const u8,
    plain: []const u8,
    boundaries: [5]Boundary,
    second_block_input_end: usize,

    fn init(allocator: std.mem.Allocator, runtime: Runtime, producer: Producer, main_plain: []const u8) !Fixture {
        const head = try producer.encode(runtime, allocator, head_plain, false);
        const body = try producer.encode(runtime, allocator, main_plain, true);
        const tail = try producer.encode(runtime, allocator, tail_plain, false);
        const wire = try std.mem.concat(allocator, u8, &.{ head, skip, body, skip_empty, tail });
        const plain = try std.mem.concat(allocator, u8, &.{ head_plain, main_plain, tail_plain });
        var blocks = try zstd.NativeFrameBlockIterator.init(body);
        try expectEqual(@as(?u64, null), blocks.header.content_size);
        try expect(blocks.header.has_checksum);
        const first = (try blocks.next()) orelse return error.MissingFirstBlock;
        const second = (try blocks.next()) orelse return error.MissingSecondBlock;
        const third = (try blocks.next()) orelse return error.MissingFinalBlock;
        try expect(first.block_type == .compressed and second.block_type == .compressed and third.last);
        try expectEqual(body.len, blocks.next_header_offset);
        const body_start = head.len + skip.len;
        const body_end = body_start + body.len;
        const body_output_end = head_plain.len + main_plain.len;
        return .{
            .wire = wire,
            .plain = plain,
            .boundaries = .{
                .{ .input_end = head.len, .output_end = head_plain.len },
                .{ .input_end = body_start, .output_end = head_plain.len, .skippable_payload_len = skip_payload.len },
                .{ .input_end = body_end, .output_end = body_output_end },
                .{ .input_end = body_end + skip_empty.len, .output_end = body_output_end, .skippable_payload_len = 0 },
                .{ .input_end = wire.len, .output_end = plain.len },
            },
            .second_block_input_end = body_start + second.next_header_offset,
        };
    }
};

const Reference = struct {
    const In = extern struct { src: [*]const u8, size: usize, pos: usize = 0 };
    const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
    const DecompressStream = *const fn (*anyopaque, *Out, *In) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const ReadSkippable = *const fn ([*]u8, usize, *c_uint, [*]const u8, usize) callconv(.c) usize;
    const checksum_wrong = 22; // ZSTD_error_checksum_wrong in zstd_errors.h.

    runtime: *Runtime,
    decompress: DecompressStream,
    get_error_code: GetErrorCode,
    read_skippable: ReadSkippable,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .decompress = runtime.library.lookup(DecompressStream, "ZSTD_decompressStream") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
            .read_skippable = runtime.library.lookup(ReadSkippable, "ZSTD_readSkippableFrame") orelse return error.ReferenceUnavailable,
        };
    }

    const Stream = struct {
        reference: Reference,
        context: *anyopaque,
        input: In,
        written: usize = 0,

        fn init(reference: Reference, wire: []const u8) !Stream {
            return .{
                .reference = reference,
                .context = reference.runtime.create_dctx() orelse return error.ReferenceUnavailable,
                .input = .{ .src = wire.ptr, .size = wire.len },
            };
        }

        fn deinit(self: Stream) void {
            _ = self.reference.runtime.free_dctx(self.context);
        }

        fn step(self: *Stream, output: []u8, limit: usize) !usize {
            const room = output[self.written..][0..@min(limit, output.len - self.written)];
            const before = self.input.pos;
            var out: Out = .{ .dst = room.ptr, .size = room.len };
            const status = self.reference.decompress(self.context, &out, &self.input);
            if (self.reference.runtime.is_error(status) != 0) {
                return if (self.reference.get_error_code(status) == checksum_wrong)
                    error.ChecksumMismatch
                else
                    error.ReferenceDecodeFailed;
            }
            if (status != 0 and before == self.input.pos and out.pos == 0) return error.ReferenceDecodeStalled;
            self.written += out.pos;
            return status;
        }

        fn element(self: *Stream, output: []u8, boundary: Boundary) !void {
            while (try self.step(output, 1021) != 0) {}
            try expectEqual(boundary.input_end, self.input.pos);
            try expectEqual(boundary.output_end, self.written);
        }
    };

    fn verify(self: Reference, fixture: Fixture, output: []u8) !void {
        var stream = try Stream.init(self, fixture.wire);
        defer stream.deinit();
        for (fixture.boundaries, 0..) |boundary, index| {
            if (index == long_frame_index) {
                for (fault_offsets) |offset| {
                    while (stream.written < offset) {
                        try expect(try stream.step(output, @min(offset - stream.written, 1021)) != 0);
                    }
                    // zdss_flush keeps its input position while draining a partially flushed block.
                    try expectEqual(fixture.second_block_input_end, stream.input.pos);
                    try expectEqualSlices(u8, fixture.plain[0..offset], output[0..stream.written]);
                }
                // Offer no new input and drain exactly the rest of that block.
                const available = stream.input.size;
                stream.input.size = stream.input.pos;
                const pending = second_block_output_end - stream.written;
                try expect(try stream.step(output, pending + 1) != 0);
                try expectEqual(second_block_output_end, stream.written);
                try expectEqual(fixture.second_block_input_end, stream.input.pos);
                stream.input.size = available;
            }
            try stream.element(output, boundary);
        }
        try expectEqualSlices(u8, fixture.plain, output);
    }

    fn verifyChecksumFailure(self: Reference, fixture: Fixture, wire: []const u8, output: []u8) !void {
        var stream = try Stream.init(self, wire);
        defer stream.deinit();
        for (fixture.boundaries[0..long_frame_index]) |boundary| try stream.element(output, boundary);
        try expectError(error.ChecksumMismatch, stream.element(output, fixture.boundaries[long_frame_index]));
        try expect(stream.written >= second_block_output_end);
        try expectEqualSlices(u8, fixture.plain[0..stream.written], output[0..stream.written]);
    }

    fn readSkippable(self: Reference, fixture: Fixture, index: usize, payload: []u8) !Skippable {
        const start = fixture.boundaries[index - 1].input_end;
        const end = fixture.boundaries[index];
        const tail = fixture.wire[start..];
        var id: c_uint = undefined;
        const len = self.read_skippable(payload.ptr, payload.len, &id, tail.ptr, tail.len);
        if (self.runtime.is_error(len) != 0) return error.ReferenceDecodeFailed;
        try expect(id <= std.math.maxInt(u4));
        try expectEqual(end.skippable_payload_len, @as(?usize, len));
        try expectEqual(end.input_end, start + skippable_header_len + len);
        return .{ .frame_offset = input_base + start, .id = @intCast(id), .payload = payload[0..len] };
    }
};

const Source = struct {
    const ObservedPayload = struct {
        read: usize = 0,
        short_reads: usize = 0,
        failures: usize = 0,
    };

    wire: []const u8,
    skip_start: usize,
    read_window: ?struct { start: usize, end: usize } = null,
    observed_payload: ?ObservedPayload = null,
    reads: usize = 0,
    rejected_reads: usize = 0,

    fn view(self: *Source) vort.ByteSource {
        // A suffix exists outside the selected span. Any attempt to read it fails.
        return .{ .context = self, .len = input_base + self.wire.len + 8, .read_at = readAt, .max_read_size = 11 };
    }

    fn readAt(raw: *anyopaque, absolute: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        self.reads += 1;
        if (absolute < input_base or absolute - input_base >= self.wire.len) {
            self.rejected_reads += 1;
            return error.SourceReadFailed;
        }
        const offset: usize = @intCast(absolute - input_base);
        if (self.read_window) |window| {
            if (offset < window.start or offset >= window.end or output.len > window.end - offset) {
                self.rejected_reads += 1;
                return error.SourceReadFailed;
            }
        }
        var amount: usize = @min(output.len, self.wire.len - offset, 7);
        const payload_start = self.skip_start + skippable_header_len;
        const payload_end = self.skip_start + skip.len;
        if (offset < payload_end and offset + amount > payload_start) {
            if (self.observed_payload) |*payload| {
                if (offset != payload_start + payload.read or output.len > payload_end - offset) {
                    self.rejected_reads += 1;
                    return error.SourceReadFailed;
                }
                if (payload.read == skippable_read_fault and payload.failures == 0) {
                    payload.failures += 1;
                    return error.SourceReadFailed;
                }
                amount = if (payload.read < skippable_read_fault)
                    @min(output.len, skippable_read_fault - payload.read)
                else
                    output.len;
                payload.read += amount;
                if (amount < output.len) payload.short_reads += 1;
            } else {
                self.rejected_reads += 1;
                return error.SourceReadFailed;
            }
        }
        const end = offset + amount;
        @memcpy(output[0..amount], self.wire[offset..end]);
        return amount;
    }
};

const SkippableRecorder = struct {
    expected: []const Skippable,
    starts: usize = 0,
    payload_read: usize = 0,
    failure: ?anyerror = null,

    fn observer(self: *SkippableRecorder) vort.ZstdSourceSinkDecoder.SkippableObserver {
        return .{ .context = self, .on_event = onEvent };
    }

    fn onEvent(context: ?*anyopaque, event: vort.ZstdSourceSinkDecoder.SkippableObservation) void {
        const self: *SkippableRecorder = @ptrCast(@alignCast(context.?));
        if (self.failure == null) self.record(event) catch |err| {
            self.failure = err;
        };
    }

    fn record(self: *SkippableRecorder, event: vort.ZstdSourceSinkDecoder.SkippableObservation) !void {
        switch (event) {
            .start => |start| {
                try expect(self.starts < self.expected.len);
                if (self.starts != 0) try expectEqual(self.expected[self.starts - 1].payload.len, self.payload_read);
                const frame = self.expected[self.starts];
                try expectEqual(self.starts, start.skippable_index);
                try expectEqual(frame.id, start.id);
                try expectEqual(frame.frame_offset, start.frame_offset);
                try expectEqual(frame.payload.len, start.payload_len);
                self.starts += 1;
                self.payload_read = 0;
            },
            .chunk => |chunk| {
                try expect(self.starts != 0);
                const frame = self.expected[self.starts - 1];
                try expectEqual(self.starts - 1, chunk.skippable_index);
                try expectEqual(frame.id, chunk.id);
                try expectEqual(self.payload_read, chunk.offset);
                const remaining = frame.payload[self.payload_read..];
                try expect(chunk.bytes.len > 0 and chunk.bytes.len <= remaining.len);
                try expectEqualSlices(u8, remaining[0..chunk.bytes.len], chunk.bytes);
                self.payload_read += chunk.bytes.len;
            },
        }
    }

    fn expectProgress(self: *const SkippableRecorder, starts: usize, payload_read: usize) !void {
        if (self.failure) |err| return err;
        try expectEqual(starts, self.starts);
        try expectEqual(payload_read, self.payload_read);
    }
};

const Sink = struct {
    bytes: []u8,
    written: usize = 0,
    fail_at: ?usize = null,
    failures: usize = 0,
    finish_calls: usize = 0,

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 251 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        if (offset != output_base + self.written or input.len > 251) return error.SinkWriteFailed;
        var amount = @min(input.len, 113);
        if (self.fail_at) |stop| {
            if (self.written == stop) {
                self.failures += 1;
                return error.SinkWriteFailed;
            }
            amount = @min(amount, stop - self.written);
        }
        const end = self.written + amount;
        if (end > self.bytes.len) return error.SinkWriteFailed;
        @memcpy(self.bytes[self.written..end], input[0..amount]);
        self.written = end;
        return amount;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.finish_calls += 1;
    }
};

fn verifyVort(fixture: Fixture, wire: []const u8, workspace: zstd.SourceFrameWorkspace, output: []u8, corrupt: bool) !void {
    var source: Source = .{ .wire = wire, .skip_start = fixture.boundaries[0].input_end };
    var sink: Sink = .{ .bytes = output };
    var decoder: vort.ZstdSourceSinkDecoder = undefined;
    try decoder.init(source.view(), workspace, .{
        .input_offset = input_base,
        .input_len = wire.len,
        .output_offset = output_base,
    });
    try expectEqual(input_base, decoder.snapshot().next_input_offset);
    try expectEqual(output_base, decoder.snapshot().next_output_offset);

    const frame_start = input_base + fixture.boundaries[long_frame_index - 1].input_end;
    if (corrupt) {
        try expectError(error.ChecksumMismatch, decoder.pump(sink.view()));
        const snapshot = decoder.snapshot();
        try expectEqual(frame_start, snapshot.next_input_offset);
        try expectEqual(head_plain.len, snapshot.complete_output_written);
        try expectEqual(fixture.boundaries[long_frame_index].output_end, sink.written);
        try expectEqual(sink.written, snapshot.output_written);
        try expectEqual(output_base + sink.written, snapshot.next_output_offset);
        try expectEqual(0, snapshot.pending_output);
        try expectEqual(1, snapshot.data_frames);
        try expectEqual(1, snapshot.skippable_frames);
        try expectEqual(skip_payload.len, snapshot.skippable_bytes);
        try expect(!snapshot.done);
        try expectEqual(0, sink.finish_calls);
        try expectEqualSlices(u8, fixture.plain[0..sink.written], output[0..sink.written]);
        return;
    }

    var reads_at_failure: usize = 0;
    for (fault_offsets, 1..) |offset, failure| {
        sink.fail_at = offset;
        try expectError(error.SinkWriteFailed, decoder.pump(sink.view()));
        try expectEqual(failure, sink.failures);
        if (failure == 2) try expectEqual(reads_at_failure, source.reads);
        reads_at_failure = source.reads;

        const snapshot = decoder.snapshot();
        try expectEqual(frame_start, snapshot.next_input_offset);
        try expectEqual(output_base + offset, snapshot.next_output_offset);
        try expectEqual(offset, snapshot.output_written);
        try expectEqual(head_plain.len, snapshot.complete_output_written);
        try expectEqual(second_block_output_end - offset, snapshot.pending_output);
        try expectEqual(1, snapshot.data_frames);
        try expectEqual(1, snapshot.skippable_frames);
        try expectEqual(skip_payload.len, snapshot.skippable_bytes);
        try expect(!snapshot.done);
        try expectEqual(offset, sink.written);
        try expectEqualSlices(u8, fixture.plain[0..offset], output[0..offset]);
    }

    sink.fail_at = null;
    const result = try decoder.pump(sink.view());
    try expectEqual(wire.len, result.input_read);
    try expectEqual(input_base + wire.len, result.next_input_offset);
    try expectEqual(output_base + fixture.plain.len, result.next_output_offset);
    try expectEqual(fixture.plain.len, result.output_written);
    try expectEqual(3, result.data_frames);
    try expectEqual(2, result.skippable_frames);
    try expectEqual(skip_payload.len, result.skippable_bytes);
    const snapshot = decoder.snapshot();
    try expect(snapshot.done);
    try expectEqual(0, snapshot.pending_output);
    try expectEqual(result.output_written, snapshot.complete_output_written);
    try expectEqual(fixture.plain.len, sink.written);
    try expectEqual(0, sink.finish_calls);
    try expectEqualSlices(u8, fixture.plain, output);
}

fn verifyCheckpointResume(
    fixture: Fixture,
    reference_output: []const u8,
    workspace: zstd.SourceFrameWorkspace,
    frame_scratch: ?[]u8,
    output: []u8,
) !void {
    const Decoder = vort.ZstdSourceSinkDecoder;
    var source: Source = .{ .wire = fixture.wire, .skip_start = fixture.boundaries[0].input_end };
    var sink: Sink = .{ .bytes = output };
    @memset(output, 0);
    var decoders: [2]Decoder = undefined;
    var options: Decoder.Options = .{
        .input_offset = input_base,
        .input_len = fixture.wire.len,
        .output_offset = output_base,
        .decode = .{
            .max_frames = fixture.boundaries.len,
            .max_skippable_bytes = skip_payload.len,
            .total_decoded_max = fixture.plain.len,
        },
    };

    for (0..fixture.boundaries.len + 1) |index| {
        const start = options.checkpoint orelse zstd.SourceStreamCheckpoint{ .compressed_offset = input_base };
        const boundary = if (index < fixture.boundaries.len) fixture.boundaries[index] else null;
        // Only this element is readable. At EOF the window is empty.
        source.read_window = .{
            .start = @intCast(start.compressed_offset - input_base),
            .end = if (boundary) |end| end.input_end else fixture.wire.len,
        };
        const previous_reads = source.reads;
        const decoder = &decoders[index % decoders.len];
        if (frame_scratch) |scratch| {
            try decoder.initVerified(source.view(), workspace, scratch, options);
        } else {
            try decoder.init(source.view(), workspace, options);
        }
        try expectEqual(previous_reads, source.reads);
        try expectEqual(start, decoder.checkpoint());
        try expectEqual(output_base + start.decoded_len, decoder.snapshot().next_output_offset);

        const end = boundary orelse {
            try expectEqual(@as(?Decoder.Result, null), try decoder.pumpNext(sink.view()));
            try expect(decoder.snapshot().done);
            try expectEqual(previous_reads, source.reads);
            try expectEqual(start, decoder.checkpoint());
            try expectEqual(fixture.plain.len, sink.written);
            try expectEqual(0, sink.finish_calls);
            break;
        };
        const expected: zstd.SourceStreamCheckpoint = .{
            .compressed_offset = input_base + end.input_end,
            .decoded_len = end.output_end,
            .data_frames = start.data_frames + @intFromBool(end.skippable_payload_len == null),
            .skippable_frames = start.skippable_frames + @intFromBool(end.skippable_payload_len != null),
            .skippable_bytes = start.skippable_bytes + (end.skippable_payload_len orelse 0),
        };
        const result = (try decoder.pumpNext(sink.view())) orelse return error.MissingElement;
        try expectEqual(Decoder.Result{
            .input_read = end.input_end,
            .output_written = expected.decoded_len,
            .next_input_offset = expected.compressed_offset,
            .next_output_offset = output_base + expected.decoded_len,
            .data_frames = expected.data_frames,
            .skippable_frames = expected.skippable_frames,
            .skippable_bytes = expected.skippable_bytes,
        }, result);
        try expectEqual(0, source.rejected_reads);
        try expectEqual(end.output_end, sink.written);
        try expectEqualSlices(u8, reference_output[0..end.output_end], output[0..sink.written]);
        const checkpoint = decoder.checkpoint();
        try expectEqual(expected, checkpoint);
        options.checkpoint = checkpoint;
    }
}

fn retrySkippableAdmission(
    decoder: *vort.ZstdSourceSinkDecoder,
    source: *Source,
    sink: *Sink,
    element_count: usize,
) !void {
    const Decoder = vort.ZstdSourceSinkDecoder;
    const snapshot = decoder.snapshot();
    const checkpoint = decoder.checkpoint();
    const header_end = source.skip_start + skip.len - skip_payload.len;
    source.read_window = .{ .start = source.skip_start, .end = header_end };
    var header_reads = source.reads;

    const retries = [_]Decoder.FrameAdmissionLimits{
        .{ .max_frames = element_count },
        .{ .max_skippable_bytes = skip_payload.len },
    };
    for (retries, 0..) |limits, index| {
        try expectError(error.OutputLimitExceeded, decoder.pumpNext(sink.view()));
        if (index == 0) {
            try expect(source.reads > header_reads);
            header_reads = source.reads;
            // The header is now retained. Even skipping the frame needs no callback.
            source.read_window = .{ .start = header_end, .end = header_end };
        }
        const failure = decoder.frameAdmissionFailure() orelse return error.MissingFrameAdmissionFailure;
        try expectEqual(Decoder.FrameAdmissionFailure{
            .reason = error.OutputLimitExceeded,
            .frame_input_offset = input_base + source.skip_start,
            .window_size = null,
            .content_size = null,
            .dictionary_id = 0,
            .quota = if (index == 0) .frames else .skippable_bytes,
            .skippable_id = 5,
            .skippable_payload_len = skip_payload.len,
        }, failure);
        try expectEqual(snapshot, decoder.snapshot());
        try expectEqual(checkpoint, decoder.checkpoint());
        try expectEqual(snapshot.output_written, sink.written);
        try expectError(error.OutputLimitExceeded, decoder.pumpNext(sink.view()));
        try decoder.retryFrameAdmission(limits);
        try expectEqual(header_reads, source.reads);
        try expect(decoder.frameAdmissionFailure() == null);
        try expectEqual(snapshot, decoder.snapshot());
        try expectEqual(checkpoint, decoder.checkpoint());
    }
}

fn retryWindowAdmission(
    decoder: *vort.ZstdSourceSinkDecoder,
    source: *Source,
    sink: *Sink,
    start: Boundary,
    end: Boundary,
) !void {
    const header = try zstd.inspectNativeFrameHeader(source.wire[start.input_end..end.input_end]);
    const first_block = start.input_end + header.payload_offset;
    const snapshot = decoder.snapshot();
    const checkpoint = decoder.checkpoint();
    const prefix_reads = source.reads;

    // Permit only the frame header during the first attempt.
    source.read_window = .{ .start = start.input_end, .end = first_block };
    try expectError(error.OutputLimitExceeded, decoder.pumpNext(sink.view()));
    try expect(source.reads > prefix_reads);
    try expectEqual(snapshot, decoder.snapshot());
    try expectEqual(checkpoint, decoder.checkpoint());
    try expectEqual(start.output_end, sink.written);
    const failure = decoder.frameAdmissionFailure() orelse return error.MissingFrameAdmissionFailure;
    try expectEqual(error.OutputLimitExceeded, failure.reason);
    try expectEqual(input_base + start.input_end, failure.frame_input_offset);
    try expectEqual(@as(?u64, header.window_size), failure.window_size);
    try expectEqual(header.content_size, failure.content_size);
    try expectEqual(header.dictionary_id, failure.dictionary_id);
    try expect(failure.quota == null);
    try expect(failure.skippable_id == null);
    try expect(failure.skippable_payload_len == null);

    // Guard the complete frame header for the rest of the decode.
    source.read_window = .{ .start = first_block, .end = end.input_end };
    const header_reads = source.reads;
    try expectError(error.OutputLimitExceeded, decoder.pumpNext(sink.view()));
    try decoder.retryFrameAdmission(.{ .max_window_size = header.window_size });
    try expectEqual(header_reads, source.reads);
    try expect(decoder.frameAdmissionFailure() == null);
    try expectEqual(snapshot, decoder.snapshot());
}

fn verifyFrameAdmissionRetry(
    fixture: Fixture,
    reference_output: []const u8,
    workspace: zstd.SourceFrameWorkspace,
    frame_scratch: ?[]u8,
    output: []u8,
) !void {
    const Decoder = vort.ZstdSourceSinkDecoder;
    var source: Source = .{ .wire = fixture.wire, .skip_start = fixture.boundaries[0].input_end };
    var sink: Sink = .{ .bytes = output };
    var decoder: Decoder = undefined;
    const options: Decoder.Options = .{
        .input_offset = input_base,
        .input_len = fixture.wire.len,
        .output_offset = output_base,
        .decode = .{
            .max_frames = 1,
            .max_skippable_bytes = skip_payload.len - 1,
            .max_window_size = 1024,
            .total_decoded_max = fixture.plain.len,
        },
        .retry_frame_admission_limits = true,
    };
    if (frame_scratch) |scratch| {
        try decoder.initVerified(source.view(), workspace, scratch, options);
    } else {
        try decoder.init(source.view(), workspace, options);
    }
    @memset(output, 0);

    for (fixture.boundaries, 0..) |end, index| {
        const start = if (index == 0) 0 else fixture.boundaries[index - 1].input_end;
        source.read_window = .{ .start = start, .end = end.input_end };
        switch (index) {
            1 => try retrySkippableAdmission(&decoder, &source, &sink, fixture.boundaries.len),
            long_frame_index => try retryWindowAdmission(&decoder, &source, &sink, fixture.boundaries[index - 1], end),
            else => {},
        }

        const reads = source.reads;
        const checkpoint = decoder.checkpoint();
        const skippable = end.skippable_payload_len != null;
        const result = (try decoder.pumpNext(sink.view())) orelse return error.MissingElement;
        try expectEqual(Decoder.Result{
            .input_read = end.input_end,
            .output_written = end.output_end,
            .next_input_offset = input_base + end.input_end,
            .next_output_offset = output_base + end.output_end,
            .data_frames = checkpoint.data_frames + @intFromBool(!skippable),
            .skippable_frames = checkpoint.skippable_frames + @intFromBool(skippable),
            .skippable_bytes = checkpoint.skippable_bytes + (end.skippable_payload_len orelse 0),
        }, result);
        if (index == 1) try expectEqual(reads, source.reads);
        try expectEqual(end.output_end, sink.written);
        try expectEqualSlices(u8, reference_output[0..end.output_end], output[0..sink.written]);
    }

    source.read_window = .{ .start = fixture.wire.len, .end = fixture.wire.len };
    try expectEqual(@as(?Decoder.Result, null), try decoder.pumpNext(sink.view()));
    try expect(decoder.snapshot().done);
    try expectEqual(0, source.rejected_reads);
    try expectEqual(0, sink.finish_calls);
}

fn verifySkippableObservation(
    fixture: Fixture,
    expected: []const Skippable,
    reference_output: []const u8,
    workspace: zstd.SourceFrameWorkspace,
    frame_scratch: ?[]u8,
    output: []u8,
) !void {
    const Decoder = vort.ZstdSourceSinkDecoder;
    var source: Source = .{
        .wire = fixture.wire,
        .skip_start = fixture.boundaries[0].input_end,
        .observed_payload = .{},
    };
    var sink: Sink = .{ .bytes = output };
    var recorder: SkippableRecorder = .{ .expected = expected };
    var decoder: Decoder = undefined;
    const options: Decoder.Options = .{
        .input_offset = input_base,
        .input_len = fixture.wire.len,
        .output_offset = output_base,
        .skippable_observer = recorder.observer(),
    };
    if (frame_scratch) |scratch| {
        try decoder.initVerified(source.view(), workspace, scratch, options);
    } else {
        try decoder.init(source.view(), workspace, options);
    }
    @memset(output, 0);

    var observed: usize = 0;
    var payload_len: usize = 0;
    var input_start: usize = 0;
    for (fixture.boundaries) |end| {
        source.read_window = .{ .start = input_start, .end = end.input_end };
        const checkpoint = decoder.checkpoint();
        if (input_start == source.skip_start) {
            var paused = decoder.snapshot();
            try expectError(error.SourceReadFailed, decoder.pumpNext(sink.view()));
            try expectEqual(1, source.observed_payload.?.failures);
            try expectEqual(1, source.observed_payload.?.short_reads);
            try expectEqual(skippable_read_fault, source.observed_payload.?.read);
            try recorder.expectProgress(1, skippable_read_fault);
            paused.skippable_payload_read = skippable_read_fault;
            try expectEqual(paused, decoder.snapshot());
            try expectEqual(checkpoint, decoder.checkpoint());
            try expectEqual(checkpoint.decoded_len, sink.written);

            // Resume with both the admitted header and observed prefix unreadable.
            source.read_window.?.start = input_start + skippable_header_len + skippable_read_fault;
        }

        const result = (try decoder.pumpNext(sink.view())) orelse return error.MissingElement;
        const skippable = end.skippable_payload_len != null;
        try expectEqual(Decoder.Result{
            .input_read = end.input_end,
            .output_written = end.output_end,
            .next_input_offset = input_base + end.input_end,
            .next_output_offset = output_base + end.output_end,
            .data_frames = checkpoint.data_frames + @intFromBool(!skippable),
            .skippable_frames = checkpoint.skippable_frames + @intFromBool(skippable),
            .skippable_bytes = checkpoint.skippable_bytes + (end.skippable_payload_len orelse 0),
        }, result);
        try expectEqual(@as(?u32, null), decoder.snapshot().skippable_payload_read);
        if (end.skippable_payload_len) |len| {
            observed += 1;
            payload_len = len;
        }
        try recorder.expectProgress(observed, payload_len);
        try expectEqual(end.output_end, sink.written);
        try expectEqualSlices(u8, reference_output[0..end.output_end], output[0..sink.written]);
        input_start = end.input_end;
    }

    source.read_window = .{ .start = input_start, .end = input_start };
    const reads = source.reads;
    try expectEqual(@as(?Decoder.Result, null), try decoder.pumpNext(sink.view()));
    try expect(decoder.snapshot().done);
    try recorder.expectProgress(expected.len, 0);
    try expectEqual(reads, source.reads);
    try expectEqual(skip_payload.len, source.observed_payload.?.read);
    try expectEqual(0, source.rejected_reads);
    try expectEqual(0, sink.finish_calls);
}

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const allocator = arena.allocator();
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const flag = args.next() orelse return error.MissingReferenceLibrary;
    if (!std.mem.eql(u8, flag, "--libzstd")) return error.UnknownArgument;
    const path = args.next() orelse return error.MissingReferenceLibrary;
    if (args.next() != null) return error.UnknownArgument;

    var runtime = try Runtime.openPath(path);
    defer runtime.deinit();
    if (!std.mem.eql(u8, runtime.version(), reference_version)) {
        std.debug.print("Expected libzstd {s}, loaded {s} from {s}\n", .{ reference_version, runtime.version(), path });
        return error.ReferenceVersionMismatch;
    }
    const reference = try Reference.init(&runtime);
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const out = &stdout.interface;
    try out.print("libzstd={s} path={s}\n", .{ runtime.version(), path });
    try out.flush();
    try @import("source_encode_interop.zig").verify(allocator, out, &runtime);
    try @import("hidden_pledge_interop.zig").verify(allocator, out, &runtime);
    try @import("stable_input_interop.zig").verify(allocator, out, &runtime);
    try @import("direct_output_interop.zig").verify(allocator, out, &runtime);
    try @import("source_skippable_encode_interop.zig").verify(allocator, out, &runtime);
    try @import("source_sink_block_interop.zig").verify(allocator, out, &runtime);
    try out.flush();

    const main_plain = try allocator.alloc(u8, 2 * block_len + 1933);
    var random = std.Random.DefaultPrng.init(0x9c3aebc93d);
    const pattern = "service=vort stage=source-sink status=ready\n";
    for (main_plain, 0..) |*byte, i| {
        byte.* = if (i % 256 < 16) random.random().int(u8) else pattern[i % pattern.len];
    }
    const reference_output = try allocator.alloc(u8, head_plain.len + main_plain.len + tail_plain.len);
    const output = try allocator.alloc(u8, reference_output.len);
    const frame_scratch = try allocator.alloc(u8, main_plain.len);
    var literal_page: [17]u8 = undefined;
    var sequence_page: [31]u8 = undefined;
    const workspace: zstd.SourceFrameWorkspace = .{
        .history = try allocator.alloc(u8, block_len),
        .staging = try allocator.alloc(u8, block_len),
        .literal_page = &literal_page,
        .sequence_page = &sequence_page,
    };

    for ([_]Producer{ .libzstd, .vort }) |producer| {
        errdefer std.debug.print("Source-to-sink differential failed for {s} wire\n", .{@tagName(producer)});
        const fixture = try Fixture.init(allocator, runtime, producer, main_plain);
        try reference.verify(fixture, reference_output);
        try verifyVort(fixture, fixture.wire, workspace, output, false);
        try expectEqualSlices(u8, reference_output, output);
        try verifyCheckpointResume(fixture, reference_output, workspace, null, output);
        try verifyCheckpointResume(fixture, reference_output, workspace, frame_scratch, output);
        if (producer == .libzstd) {
            try verifyFrameAdmissionRetry(fixture, reference_output, workspace, null, output);
            try verifyFrameAdmissionRetry(fixture, reference_output, workspace, frame_scratch, output);
            try out.print("producer=libzstd frame_admission_retry_modes=2 frame_admission_quota_rejections_per_mode=2 frame_admission_header_replays=0 frame_admission_skippable_payload_reads=0 status=ok\n", .{});

            var payload: [skip_payload.len]u8 = undefined;
            const skippables = [_]Skippable{
                try reference.readSkippable(fixture, 1, &payload),
                try reference.readSkippable(fixture, 3, &.{}),
            };
            try verifySkippableObservation(fixture, &skippables, reference_output, workspace, null, output);
            try verifySkippableObservation(fixture, &skippables, reference_output, workspace, frame_scratch, output);
            try out.print("producer=libzstd skippable_observer_modes=2 skippable_observed_frames={d} skippable_observed_bytes={d} skippable_source_retries_per_mode=1 skippable_header_replays=0 skippable_payload_replays=0 status=ok\n", .{
                skippables.len, payload.len,
            });
        }

        const damaged = try allocator.dupe(u8, fixture.wire);
        damaged[fixture.boundaries[long_frame_index].input_end - 1] ^= 0x80;
        try reference.verifyChecksumFailure(fixture, damaged, reference_output);
        try verifyVort(fixture, damaged, workspace, output, true);
        try out.print("producer={s} wire={d} decoded={d} blocks_in_long_frame=3 sink_retries=2 checksum_rejected=true checkpoint_elements={d} checkpoint_modes=2 status=ok\n", .{
            @tagName(producer), fixture.wire.len, fixture.plain.len, fixture.boundaries.len,
        });
        try out.flush();
    }
    try @import("source_verified_sink_interop.zig").verify(allocator, out, &runtime);
    try out.flush();
}
