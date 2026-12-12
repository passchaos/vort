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
const source_offset: u64 = (@as(u64, 1) << 32) + 41;
const output_offset: u64 = (@as(u64, 2) << 32) + 83;
const max_read_size = 19;
const max_write_size = 11;
const raw_flush_end = 128;
const raw_metadata_end = 157;
const raw_plaintext_len = 211;
const raw_metadata = "source metadata\x00\xff\x81";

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
    try verifyRawDictionaries(allocator, out, reference, set_metadata);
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

    var reference_output: [plaintext.len + 1]u8 = undefined;
    try decodeReference(reference, set_metadata, .{
        .wire = output.bytes[0..output.written],
        .plaintext = plaintext,
        .metadata = metadata,
        .flush = .{ .wire_end = flush_end, .plaintext_end = prefix.len },
        .after_metadata = .{ .wire_end = metadata_end, .plaintext_end = prefix.len + middle.len },
    }, &reference_output);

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

fn verifyRawDictionaries(
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    reference: *const Runtime,
    set_metadata: ?SetMetadataCallbacks,
) !void {
    if (reference.decoder_attach_dictionary == null) {
        return out.print(
            "br_source_encode_raw_dictionary_interop=skipped reason=libbrotli_missing_raw_attach reference_version={x}\n",
            .{reference.decoder_version()},
        );
    }

    // Deterministic, disjoint high-entropy regions make the RAW references
    // observable when either the order or the presence of the chunks changes.
    var prng = std.Random.DefaultPrng.init(19);
    var raw_a: [4096]u8 = undefined;
    var raw_b: [4096]u8 = undefined;
    prng.random().bytes(&raw_a);
    prng.random().bytes(&raw_b);
    const first: vort.BrotliSharedDictionary = .{ .raw_prefixes = &.{ &raw_a, &raw_b } };
    const second: vort.BrotliSharedDictionary = .{ .raw_prefixes = &.{ &raw_b, &raw_a } };
    var prepared = try vort.BrotliPreparedEncodeDictionary.init(allocator, first);
    defer prepared.deinit();
    var plain: [raw_plaintext_len]u8 = undefined;
    @memcpy(plain[0..raw_flush_end], raw_b[701..][0..raw_flush_end]);
    @memcpy(plain[raw_flush_end..raw_metadata_end], raw_a[1137..][0 .. raw_metadata_end - raw_flush_end]);
    @memcpy(plain[raw_metadata_end..], raw_b[1500..][0 .. raw_plaintext_len - raw_metadata_end]);

    var output: Output = .{};
    var scratch: [17]u8 = undefined;
    var encoder = try vort.BrotliSourceEncoder.init(allocator, .{
        .encode = .{
            .block_len = 256,
            .expected_input_len = plain.len,
            .stream = .{ .quality = 5, .window_bits = 18, .shared_dictionary = prepared.view() },
        },
        .output_offset = output_offset,
        .max_output_len = output.bytes.len,
    }, &scratch);
    defer encoder.deinit();
    try verifyRawStream(&encoder, &output, reference, set_metadata, &plain, first.raw_prefixes);
    try encoder.nextStream(.{
        .block_len = 256,
        .expected_input_len = plain.len,
        .stream = .{ .quality = 11, .window_bits = 18, .shared_dictionary = second },
    });
    try verifyRawStream(&encoder, &output, reference, set_metadata, &plain, second.raw_prefixes);
    const finished = encoder.snapshot();
    if (finished.stream_count != 2 or finished.input_read != 2 * plain.len or finished.metadata_read != 2 * raw_metadata.len)
        return error.RawDictionaryNextStreamProgressMismatch;

    try out.print(
        "br_source_encode_raw_dictionary_interop=ok reference_version={x} streams=2 qualities=5,11 wrong_order_cases=2 missing_dictionary_cases=2 libbrotli_metadata_callbacks={}\n",
        .{ reference.decoder_version(), set_metadata != null },
    );
}

fn verifyRawStream(
    encoder: *vort.BrotliSourceEncoder,
    output: *Output,
    reference: *const Runtime,
    set_metadata: ?SetMetadataCallbacks,
    plain: *const [raw_plaintext_len]u8,
    raw_dictionaries: []const []const u8,
) !void {
    const initial = encoder.snapshot();
    const start = output.written;
    const sink = output.sink();
    var input: Input = .{ .bytes = plain };
    const source = input.source();
    try encoder.writeSource(source, .{ .offset = source_offset, .len = raw_flush_end }, sink);

    const flush_failure = output.written + 1;
    output.fail_at = flush_failure;
    try expectFailure(encoder.flush(sink), error.SinkWriteFailed);
    if (output.fail_at != null or output.written != flush_failure or encoder.snapshot().output_written != flush_failure or
        encoder.snapshot().pending_output == 0) return error.FlushRetryProgressMismatch;
    try encoder.flush(sink);
    const flush_end = output.written;
    try encoder.writeSource(source, .{ .offset = source_offset + raw_flush_end, .len = raw_metadata_end - raw_flush_end }, sink);

    // Interrupt the metadata source after its header and some body bytes have
    // drained, then fail after the sink accepts part of the next body span.
    const metadata_read_failure = 7;
    var body: Input = .{ .bytes = raw_metadata, .fail_at = metadata_read_failure };
    const body_source = body.source();
    const body_range: vort.BrotliSourceEncoder.InputRange = .{ .offset = source_offset, .len = raw_metadata.len };
    try expectFailure(encoder.writeMetadata(body_source, body_range, sink), error.SourceReadFailed);
    if (body.fail_at != null or encoder.snapshot().metadata_read != initial.metadata_read + metadata_read_failure)
        return error.MetadataRetryProgressMismatch;

    const metadata_sink_failure = output.written + 1;
    const short_writes_before_metadata_failure = output.short_writes;
    output.fail_at = metadata_sink_failure;
    try expectFailure(encoder.writeMetadata(body_source, body_range, sink), error.SinkWriteFailed);
    const pending = encoder.snapshot();
    if (output.fail_at != null or output.written != metadata_sink_failure or pending.output_written != metadata_sink_failure or
        output.short_writes == short_writes_before_metadata_failure or
        pending.metadata_read != initial.metadata_read + body.delivered or body.delivered <= metadata_read_failure or
        pending.pending_output == 0) return error.MetadataSinkRetryProgressMismatch;
    try encoder.writeMetadata(body_source, body_range, sink);
    const metadata_end = output.written;

    try encoder.writeSource(source, .{ .offset = source_offset + raw_metadata_end, .len = plain.len - raw_metadata_end }, sink);
    const finish_failure = output.written + 1;
    output.fail_at = finish_failure;
    try expectFailure(encoder.finish(sink), error.SinkWriteFailed);
    if (output.fail_at != null or output.written != finish_failure or encoder.snapshot().output_written != finish_failure or
        encoder.snapshot().pending_output == 0) return error.FinishRetryProgressMismatch;
    const result = try encoder.finish(sink);
    const finished = encoder.snapshot();
    const wire = output.bytes[start..output.written];
    if (!finished.done or finished.stream_input != plain.len or finished.stream_output_written != wire.len or
        finished.encoded_output != output.written or finished.pending_output != 0 or
        result.input_read != initial.input_read + plain.len or result.metadata_read != initial.metadata_read + raw_metadata.len or
        result.output_written != output.written or result.next_output_offset != output_offset + output.written)
        return error.VortFinishMismatch;

    var decoded: [raw_plaintext_len + 1]u8 = undefined;
    try decodeReference(reference, set_metadata, .{
        .wire = wire,
        .plaintext = plain,
        .metadata = raw_metadata,
        .flush = .{ .wire_end = flush_end - start, .plaintext_end = raw_flush_end },
        .after_metadata = .{ .wire_end = metadata_end - start, .plaintext_end = raw_metadata_end },
        .raw_dictionaries = raw_dictionaries,
    }, &decoded);

    const reversed = [_][]const u8{ raw_dictionaries[1], raw_dictionaries[0] };
    for ([_][]const []const u8{ &reversed, &.{} }) |incorrect_dictionaries| {
        const len = reference.decodeWithRawDictionariesInto(wire, &decoded, incorrect_dictionaries) catch |err| switch (err) {
            error.ReferenceDecodeFailed => continue,
            else => return err,
        };
        if (std.mem.eql(u8, decoded[0..len], plain)) return error.RawDictionaryDependencyMismatch;
    }
}

fn expectFailure(outcome: anytype, expected: anyerror) !void {
    if (outcome) |_| return error.CallbackFailureNotReported else |err| {
        if (err != expected) return err;
    }
}

const MetadataObserver = struct {
    expected: []const u8,
    started: bool = false,
    remaining: []const u8 = "",
    valid: bool = true,

    fn start(raw: *anyopaque, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(raw));
        // A byte-aligned flush may include an empty metadata block.
        if (size == 0) return;
        if (self.started or size != self.expected.len) {
            self.valid = false;
            return;
        }
        self.started = true;
        self.remaining = self.expected;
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

const Boundary = struct { wire_end: usize, plaintext_end: usize };
const ReferenceStream = struct {
    wire: []const u8,
    plaintext: []const u8,
    metadata: []const u8,
    flush: Boundary,
    after_metadata: Boundary,
    raw_dictionaries: []const []const u8 = &.{},
};

fn decodeReference(
    reference: *const Runtime,
    set_metadata: ?SetMetadataCallbacks,
    stream: ReferenceStream,
    decoded: []u8,
) !void {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);
    if (stream.raw_dictionaries.len != 0) {
        const attach = reference.decoder_attach_dictionary orelse return error.ReferenceUnavailable;
        for (stream.raw_dictionaries) |dictionary| {
            if (attach(state, 0, dictionary.len, dictionary.ptr) == 0) return error.ReferenceDictionaryAttachFailed;
        }
    }
    var observer: MetadataObserver = .{ .expected = stream.metadata };
    if (set_metadata) |set| set(@ptrCast(state), MetadataObserver.start, MetadataObserver.chunk, &observer);

    var available_out: usize = decoded.len;
    var next_out: [*]u8 = decoded.ptr;
    var begin: usize = 0;
    const boundaries = [_]Boundary{ stream.flush, stream.after_metadata, .{ .wire_end = stream.wire.len, .plaintext_end = stream.plaintext.len } };
    for (boundaries, 0..) |boundary, index| {
        const expected: ReferenceStatus = if (index == boundaries.len - 1) .success else .needs_input;
        const plain_end = boundary.plaintext_end;
        var available_in = boundary.wire_end - begin;
        var next_in: [*]const u8 = stream.wire[begin..boundary.wire_end].ptr;
        if (reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null) != @intFromEnum(expected) or
            available_in != 0 or decoded.len - available_out != plain_end or
            !std.mem.eql(u8, decoded[0..plain_end], stream.plaintext[0..plain_end])) return error.ReferencePlaintextMismatch;
        if (set_metadata != null and (!observer.valid or observer.started != (index != 0) or observer.remaining.len != 0))
            return error.ReferenceMetadataMismatch;
        begin = boundary.wire_end;
    }
}
