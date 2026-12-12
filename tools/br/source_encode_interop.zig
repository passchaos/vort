const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libbrotli_runtime.zig").Runtime;

const MetadataStart = *const fn (*anyopaque, usize) callconv(.c) void;
const MetadataChunk = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) void;
const SetMetadataCallbacks = *const fn (*anyopaque, MetadataStart, MetadataChunk, *anyopaque) callconv(.c) void;
const ReferenceStatus = enum(c_int) { success = 1, needs_input = 2 };

const prefix = "<html><body>Brotli callback encoding prefix.</body></html>\n" ** 4;
const middle = "Pending plaintext must be decoded before source metadata.\n";
const suffix = "The last plaintext bytes are published when finishing.\n";
const plaintext = prefix ++ middle ++ suffix;
const metadata = "\x00\xff\x81metadata\x00\x9c" ** 7;
const source_offset: u64 = 41;
const output_offset: u64 = 83;
const max_read_size = 19;
const max_write_size = 11;

const Input = struct {
    bytes: []const u8,
    fail_at: ?usize = null,
    delivered: usize = 0,
    short_reads: usize = 0,

    fn source(self: *Input) vort.ByteSource {
        return .{
            .context = self,
            .len = source_offset + self.bytes.len + 1,
            .max_read_size = max_read_size,
            .read_at = readAt,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != source_offset + self.delivered or output.len == 0 or
            output.len > @min(max_read_size, self.bytes.len - self.delivered)) return error.SourceReadFailed;
        var count = @min(output.len, 5);
        if (self.fail_at) |at| {
            if (self.delivered == at) {
                self.fail_at = null;
                return error.SourceReadFailed;
            }
            count = @min(count, at - self.delivered);
        }
        @memcpy(output[0..count], self.bytes[self.delivered..][0..count]);
        self.delivered += count;
        self.short_reads += @intFromBool(count < output.len);
        return count;
    }
};

const Output = struct {
    bytes: [plaintext.len + metadata.len + 512]u8 = undefined,
    fail_at: ?usize = null,
    written: usize = 0,
    short_writes: usize = 0,

    fn sink(self: *Output) vort.ByteSink {
        return .{ .context = self, .max_write_size = max_write_size, .write_at = writeAt, .set_len = setLen };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (offset != output_offset + self.written or input.len == 0 or
            input.len > @min(max_write_size, self.bytes.len - self.written)) return error.SinkWriteFailed;
        var count = @min(input.len, 3);
        if (self.fail_at) |at| {
            if (self.written == at) {
                self.fail_at = null;
                return error.SinkWriteFailed;
            }
            count = @min(count, at - self.written);
        }
        @memcpy(self.bytes[self.written..][0..count], input[0..count]);
        self.written += count;
        self.short_writes += @intFromBool(count < input.len);
        return count;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: *const Runtime) !void {
    var decoder = reference.decoder;
    const set_metadata = decoder.lookup(SetMetadataCallbacks, "BrotliDecoderSetMetadataCallbacks");
    inline for (.{
        .{ "planned", vort.BrotliSourceEncoder },
        .{ "stored", vort.BrotliStoredSourceEncoder },
        .{ "static_dictionary", vort.BrotliStaticDictionarySourceEncoder },
    }) |entry| {
        verifyEncoder(entry[1], allocator, reference, set_metadata) catch |err| {
            std.debug.print("Brotli source encoder={s} error={s}\n", .{ entry[0], @errorName(err) });
            return err;
        };
    }
    try out.print(
        "br_source_encode_interop=ok encoders=3 input_pledge_cases=3 next_stream_cases=3 libbrotli_metadata_callbacks={} plaintext={d} metadata={d}\n",
        .{ set_metadata != null, plaintext.len, metadata.len },
    );
}

fn verifyEncoder(
    comptime Encoder: type,
    allocator: std.mem.Allocator,
    reference: *const Runtime,
    set_metadata: ?SetMetadataCallbacks,
) !void {
    var scratch: [31]u8 = undefined;
    var output: Output = .{};
    const sink = output.sink();
    var encoder = try Encoder.init(allocator, .{
        .encode = .{ .block_len = 96, .expected_input_len = plaintext.len },
        .output_offset = output_offset,
        .max_output_len = output.bytes.len,
    }, &scratch);
    defer encoder.deinit();

    const prefix_failure = 119;
    var first: Input = .{ .bytes = prefix, .fail_at = prefix_failure };
    const first_source = first.source();
    const first_range: Encoder.InputRange = .{ .offset = source_offset, .len = prefix.len };
    try expectFailure(encoder.writeSource(first_source, first_range, sink), error.SourceReadFailed);
    if (first.fail_at != null or encoder.snapshot().input_read != prefix_failure or
        encoder.snapshot().output_written != output.written) return error.SourceRetryProgressMismatch;
    try encoder.writeSource(first_source, first_range, sink);

    const flush_failure = output.written + 5;
    output.fail_at = flush_failure;
    try expectFailure(encoder.flush(sink), error.SinkWriteFailed);
    if (output.fail_at != null or output.written != flush_failure or
        encoder.snapshot().output_written != flush_failure or encoder.snapshot().pending_output == 0)
        return error.FlushRetryProgressMismatch;
    try encoder.flush(sink);
    const flush_end = output.written;
    const flushed = encoder.snapshot();
    if (flushed.done or flushed.input_read != prefix.len or flushed.output_written != flush_end or
        flushed.pending_output != 0 or flushed.buffered_input != 0) return error.VortFlushMismatch;

    var second: Input = .{ .bytes = middle };
    try encoder.writeSource(second.source(), .{ .offset = source_offset, .len = middle.len }, sink);
    const metadata_failure = 17;
    var body: Input = .{ .bytes = metadata, .fail_at = metadata_failure };
    const body_source = body.source();
    const body_range: Encoder.InputRange = .{ .offset = source_offset, .len = metadata.len };
    try expectFailure(encoder.writeMetadata(body_source, body_range, sink), error.SourceReadFailed);
    const interrupted = encoder.snapshot();
    if (body.fail_at != null or interrupted.metadata_read != metadata_failure or
        interrupted.input_read != prefix.len + middle.len or interrupted.output_written != output.written)
        return error.MetadataRetryProgressMismatch;

    const metadata_sink_failure = output.written + 2;
    output.fail_at = metadata_sink_failure;
    try expectFailure(encoder.writeMetadata(body_source, body_range, sink), error.SinkWriteFailed);
    const pending_metadata = encoder.snapshot();
    if (output.fail_at != null or pending_metadata.metadata_read != body.delivered or
        pending_metadata.metadata_read <= metadata_failure or pending_metadata.output_written != metadata_sink_failure or
        pending_metadata.pending_output == 0) return error.MetadataSinkRetryProgressMismatch;
    try encoder.writeMetadata(body_source, body_range, sink);
    const metadata_end = output.written;

    var last: Input = .{ .bytes = suffix };
    const before_last = encoder.snapshot();
    try expectFailure(encoder.finish(sink), error.SizeMismatch);
    try expectFailure(encoder.writeSource(last.source(), .{ .offset = source_offset, .len = suffix.len + 1 }, sink), error.SizeMismatch);
    if (!std.meta.eql(before_last, encoder.snapshot()) or last.delivered != 0 or output.written != metadata_end)
        return error.InputPledgeRejectionProgressMismatch;
    try encoder.writeSource(last.source(), .{ .offset = source_offset, .len = suffix.len }, sink);
    const finish_failure = output.written + 1;
    output.fail_at = finish_failure;
    try expectFailure(encoder.finish(sink), error.SinkWriteFailed);
    if (output.fail_at != null or output.written != finish_failure or encoder.snapshot().output_written != finish_failure)
        return error.FinishRetryProgressMismatch;
    try expectFailure(encoder.nextStream(.{}), error.InvalidStreamState);
    const result = try encoder.finish(sink);
    const finished = encoder.snapshot();
    if (!finished.done or finished.input_read != plaintext.len or finished.metadata_read != metadata.len or
        finished.output_written != output.written or finished.encoded_output != output.written or
        finished.buffered_input != 0 or finished.pending_output != 0 or result.input_read != plaintext.len or
        result.metadata_read != metadata.len or result.output_written != output.written or
        result.next_output_offset != output_offset + output.written)
        return error.VortFinishMismatch;
    if (first.delivered != prefix.len or second.delivered != middle.len or last.delivered != suffix.len or
        body.delivered != metadata.len or first.short_reads == 0 or body.short_reads == 0 or output.short_writes == 0)
        return error.CallbackScheduleMismatch;

    try decodeReference(reference, set_metadata, output.bytes[0..output.written], flush_end, metadata_end);

    const first_wire_len = output.written;
    try encoder.nextStream(.{ .block_len = 31, .expected_input_len = suffix.len });
    var next_input: Input = .{ .bytes = suffix };
    try encoder.writeSource(next_input.source(), .{ .offset = source_offset, .len = suffix.len }, sink);
    const next = try encoder.finish(sink);
    const state = encoder.snapshot();
    const wire = output.bytes[first_wire_len..output.written];
    if (state.stream_count != 2 or state.stream_input != suffix.len or state.stream_output_written != wire.len or
        next.input_read != plaintext.len + suffix.len or next.metadata_read != metadata.len or
        next.output_written != output.written or next.next_output_offset != output_offset + output.written)
        return error.NextStreamProgressMismatch;
    var decoded: [suffix.len]u8 = undefined;
    var decoded_len: usize = decoded.len;
    if (reference.decompress(wire.len, wire.ptr, &decoded_len, &decoded) != 1 or decoded_len != suffix.len or
        !std.mem.eql(u8, &decoded, suffix)) return error.NextStreamReferenceMismatch;
}

fn expectFailure(outcome: anytype, expected: anyerror) !void {
    if (outcome) |_| return error.CallbackFailureNotReported else |err| {
        if (err != expected) return err;
    }
}

const MetadataObserver = struct {
    started: bool = false,
    remaining: []const u8 = "",
    valid: bool = true,

    fn start(raw: *anyopaque, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(raw));
        // A byte-aligned flush may include an empty metadata block.
        if (size == 0) return;
        if (self.started or size != metadata.len) {
            self.valid = false;
            return;
        }
        self.started = true;
        self.remaining = metadata;
    }

    fn chunk(raw: *anyopaque, data: [*]const u8, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(raw));
        if (size == 0 or size > self.remaining.len or !std.mem.eql(u8, self.remaining[0..size], data[0..size])) {
            self.valid = false;
            return;
        }
        self.remaining = self.remaining[size..];
    }
};

fn decodeReference(
    reference: *const Runtime,
    set_metadata: ?SetMetadataCallbacks,
    wire: []const u8,
    flush_end: usize,
    metadata_end: usize,
) !void {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    var observer: MetadataObserver = .{};
    if (set_metadata) |set| set(@ptrCast(state), MetadataObserver.start, MetadataObserver.chunk, &observer);

    var decoded: [plaintext.len + 1]u8 = undefined;
    var available_out: usize = decoded.len;
    var next_out: [*]u8 = &decoded;
    var begin: usize = 0;
    for ([_]usize{ flush_end, metadata_end, wire.len }, [_]usize{ prefix.len, prefix.len + middle.len, plaintext.len }) |end, plain_end| {
        const expected: ReferenceStatus = if (plain_end == plaintext.len) .success else .needs_input;
        var available_in = end - begin;
        var next_in: [*]const u8 = wire[begin..end].ptr;
        if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(expected) or
            available_in != 0 or decoded.len - available_out != plain_end or
            !std.mem.eql(u8, decoded[0..plain_end], plaintext[0..plain_end])) return error.ReferencePlaintextMismatch;
        if (set_metadata != null and (!observer.valid or observer.started != (plain_end > prefix.len) or observer.remaining.len != 0))
            return error.ReferenceMetadataMismatch;
        begin = end;
    }
}
