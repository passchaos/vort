//! Compare Brotli source and sink progress with libbrotli's streaming decoder.
const std = @import("std");
const vort = @import("vort");
const br = vort.br;
const libbrotli = @import("libbrotli_runtime.zig");

const TakeOutput = *const fn (*anyopaque, *usize) callconv(.c) ?[*]const u8;
const ReferenceStatus = enum(c_int) { failure = 0, success = 1, needs_input = 2, needs_output = 3, _ };

const window_bits = 16;
const window_len = 1 << window_bits;
const random_prefix_len = 40 * 1024 + 13;
const payload_len = 2 * window_len + 313;
const metadata = "\x00Brotli metadata\xff, outside the decoded payload";
const suffix = "\xffbytes belonging to the next source consumer\x00";
const input_offset: u64 = (1 << 32) + 17;
const output_offset: u64 = (1 << 33) + 19;
const source_max = 191;
const sink_max = 61;
const source_failure_at = 131;
const sink_failure_at = window_len + 17;

const Schedule = enum {
    bytewise,
    uneven,

    fn readGrant(self: Schedule, index: usize) usize {
        const chunks = [_]usize{ 113, 19, 71, 5, 1, 163, 41 };
        return switch (self) {
            .bytewise => 1,
            .uneven => chunks[index % chunks.len],
        };
    }

    fn writeGrant(self: Schedule, index: usize) usize {
        const chunks = [_]usize{ 17, 1, 29, 7, 3, 37 };
        return switch (self) {
            .bytewise => 1,
            .uneven => chunks[index % chunks.len],
        };
    }
};

const Input = struct {
    bytes: []const u8,
    schedule: Schedule,
    fail_at: ?usize,
    failed: bool = false,
    delivered: usize = 0,
    calls: usize = 0,
    attempts: usize = 0,
    short_reads: usize = 0,

    fn source(self: *Input) vort.ByteSource {
        return .{
            .context = self,
            .len = input_offset + self.bytes.len,
            .max_read_size = source_max,
            .read_at = readAt,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        if (offset != input_offset + self.delivered or output.len == 0 or
            output.len > @min(source_max, self.bytes.len - self.delivered)) return error.SourceReadFailed;
        var count = @min(output.len, self.schedule.readGrant(self.calls));
        if (self.fail_at) |at| {
            if (self.delivered == at) {
                self.failed = true;
                return error.SourceReadFailed;
            }
            count = @min(count, at - self.delivered);
        }
        @memcpy(output[0..count], self.bytes[self.delivered..][0..count]);
        self.delivered += count;
        self.calls += 1;
        self.short_reads += @intFromBool(count < output.len);
        return count;
    }
};

const Output = struct {
    expected: []const u8,
    schedule: Schedule,
    fail_at: ?usize,
    input_boundary: ?struct { source: *const Input, len: usize } = null,
    reads_at_first_write: ?usize = null,
    failed: bool = false,
    written: usize = 0,
    calls: usize = 0,
    attempts: usize = 0,
    short_writes: usize = 0,

    fn sink(self: *Output) vort.ByteSink {
        return .{
            .context = self,
            .max_write_size = sink_max,
            .write_at = writeAt,
            .set_len = setLen,
        };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        if (self.input_boundary) |boundary| {
            if (boundary.source.delivered < boundary.len) return error.SinkWriteFailed;
            if (self.reads_at_first_write) |reads| {
                if (boundary.source.attempts != reads) return error.SinkWriteFailed;
            } else {
                self.reads_at_first_write = boundary.source.attempts;
            }
        }
        if (offset != output_offset + self.written or input.len == 0 or
            input.len > @min(sink_max, self.expected.len - self.written)) return error.SinkWriteFailed;
        var count = @min(input.len, self.schedule.writeGrant(self.calls));
        if (self.fail_at) |at| {
            if (self.written == at) {
                self.failed = true;
                return error.SinkWriteFailed;
            }
            count = @min(count, at - self.written);
        }
        if (!std.mem.eql(u8, input[0..count], self.expected[self.written..][0..count]))
            return error.SinkWriteFailed;
        self.written += count;
        self.calls += 1;
        self.short_writes += @intFromBool(count < input.len);
        return count;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        return error.SinkWriteFailed;
    }
};

const ReferenceResult = struct {
    input_read: usize,
    fetched_suffix: bool,
    output_spans: usize,
};

fn decodeReference(
    reference: *const libbrotli.Runtime,
    take_output: TakeOutput,
    bytes: []const u8,
    plain: []const u8,
    schedule: Schedule,
) !ReferenceResult {
    const state = reference.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer reference.destroy_decoder(state);

    var delivered: usize = 0;
    var read_calls: usize = 0;
    var written: usize = 0;
    var output_spans: usize = 0;
    var available_in: usize = 0;
    var next_in = bytes.ptr;
    var status: ReferenceStatus = .needs_input;
    while (true) {
        if (status == .needs_input) {
            if (available_in != 0) return error.ReferenceDecodeProgress;
            if (delivered == bytes.len) return error.ReferenceDecodeTruncated;
            available_in = @min(bytes.len - delivered, schedule.readGrant(read_calls));
            delivered += available_in;
            read_calls += 1;
        }

        const offered = available_in;
        var available_out: usize = 0;
        var unused_output: [1]u8 = undefined;
        var next_out: [*]u8 = &unused_output;
        status = @enumFromInt(reference.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null));
        if (available_in > offered or next_in != bytes.ptr + (delivered - available_in))
            return error.ReferenceDecodeProgress;

        const prior_written = written;
        while (true) {
            var count: usize = if (schedule == .bytewise) 1 else 0;
            const span = take_output(state, &count);
            if (count == 0) break;
            if ((schedule == .bytewise and count > 1) or count > plain.len - written or span == null)
                return error.ReferenceDecodeOutput;
            if (!std.mem.eql(u8, span.?[0..count], plain[written..][0..count]))
                return error.ReferenceDecodeOutput;
            written += count;
            output_spans += 1;
        }

        switch (status) {
            .success => {
                if (written != plain.len) return error.ReferenceDecodeOutput;
                return .{
                    .input_read = delivered - available_in,
                    .fetched_suffix = available_in != 0,
                    .output_spans = output_spans,
                };
            },
            .needs_input => {},
            .needs_output => if (offered == available_in and prior_written == written)
                return error.ReferenceDecodeProgress,
            else => return error.ReferenceDecodeFailed,
        }
    }
}

const Coverage = struct {
    reference_decodes: usize = 0,
    vort_decodes: usize = 0,
    reference_suffixes: usize = 0,
    vort_suffixes: usize = 0,
    reference_spans: usize = 0,
    short_reads: usize = 0,
    short_writes: usize = 0,
    source_retries: usize = 0,
    sink_retries: usize = 0,
    next_stream_transitions: usize = 0,
    verified_decodes: usize = 0,
    verified_strict_refusals: usize = 0,
    verified_next_stream_transitions: usize = 0,
};

fn checkVort(
    comptime Decoder: type,
    storage: anytype,
    bytes: []const u8,
    plain: []const u8,
    expected_metadata: []const u8,
    frame_len: usize,
    schedule: Schedule,
    coverage: *Coverage,
) !void {
    errdefer std.log.err("Brotli source decoder history={s}", .{if (Decoder == br.SourceDecoder) "owned" else "caller"});
    var scratch: [257]u8 = undefined;
    var captured_metadata: [metadata.len]u8 = @splat(0xa5);
    var captured_lengths = [_]usize{std.math.maxInt(usize)};
    const retry = plain.len > sink_failure_at and schedule == .uneven;
    var input: Input = .{
        .bytes = bytes,
        .schedule = schedule,
        .fail_at = if (retry) source_failure_at else null,
    };
    var output: Output = .{
        .expected = plain,
        .schedule = schedule,
        .fail_at = if (retry) sink_failure_at else null,
    };
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .input_len = if (schedule == .uneven) bytes.len else null,
        .output_offset = output_offset,
        .decode = .{
            .max_output_len = plain.len,
            .expected_output_len = plain.len,
            .allow_trailing_data = true,
            .metadata_output = &captured_metadata,
            .metadata_block_lengths = &captured_lengths,
        },
    }, storage, &scratch);
    defer decoder.deinit();

    if (retry) {
        if (decoder.pump(input.source(), output.sink())) |_| return error.MissingSourceFailure else |err| {
            if (err != error.SourceReadFailed) return err;
        }
        const after_read = decoder.snapshot();
        if (!input.failed or input.delivered != source_failure_at or after_read.done or
            after_read.input_read != source_failure_at or after_read.output_written != output.written or
            after_read.pending_output != 0 or output.failed) return error.SourceFailureProgress;
        input.fail_at = null;
        coverage.source_retries += 1;

        if (decoder.pump(input.source(), output.sink())) |_| return error.MissingSinkFailure else |err| {
            if (err != error.SinkWriteFailed) return err;
        }
        const after_write = decoder.snapshot();
        if (!output.failed or output.written != sink_failure_at or after_write.done or
            after_write.output_written != output.written or after_write.pending_output == 0 or
            after_write.decoded_output != after_write.output_written + after_write.pending_output)
            return error.SinkFailureProgress;
        output.fail_at = null;
        coverage.sink_retries += 1;
    }

    const result = try decoder.pump(input.source(), output.sink());
    const done = decoder.snapshot();
    if (result.input_read != frame_len or result.next_input_offset != input_offset + frame_len or
        result.output_written != plain.len or result.next_output_offset != output_offset + plain.len or
        output.written != plain.len or !done.done or done.pending_output != 0 or
        done.decoded_output != plain.len or done.output_written != plain.len)
        return error.VortSourceDecodeProgress;
    if (expected_metadata.len > 0) {
        if (captured_lengths[0] != expected_metadata.len or
            !std.mem.eql(u8, expected_metadata, captured_metadata[0..expected_metadata.len]))
            return error.VortSourceDecodeMetadata;
    } else if (captured_lengths[0] != std.math.maxInt(usize)) {
        return error.VortSourceDecodeMetadata;
    }

    const read_calls = input.calls;
    const write_calls = output.calls;
    const repeated = try decoder.pump(input.source(), output.sink());
    if (!std.meta.eql(result, repeated) or read_calls != input.calls or write_calls != output.calls)
        return error.VortSourceDecodeAfterDone;
    if (retry and (input.short_reads == 0 or output.short_writes == 0)) return error.MissingShortCallbacks;
    coverage.vort_decodes += 1;
    coverage.vort_suffixes += @intFromBool(input.delivered > frame_len);
    coverage.short_reads += input.short_reads;
    coverage.short_writes += output.short_writes;
}

fn checkFixture(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutput,
    name: []const u8,
    wire: []const u8,
    plain: []const u8,
    expected_metadata: []const u8,
    coverage: *Coverage,
) !void {
    errdefer std.log.err("Brotli source differential fixture={s} wire_bytes={d} plaintext_bytes={d}", .{ name, wire.len, plain.len });
    if (plain.len != 0 and (wire.len <= 32 * 1024 or wire.len >= plain.len or plain.len <= 2 * window_len))
        return error.MissingLargeFixture;
    const bytes = try std.mem.concat(allocator, u8, &.{ wire, suffix });
    defer allocator.free(bytes);
    const history = try allocator.alloc(u8, window_len);
    defer allocator.free(history);

    for (std.enums.values(Schedule)) |schedule| {
        errdefer std.log.err("Brotli source differential schedule={s}", .{@tagName(schedule)});
        const decoded = try decodeReference(reference, take_output, bytes, plain, schedule);
        if (decoded.input_read != wire.len or (plain.len != 0 and decoded.output_spans < 2))
            return error.ReferenceDecodeBoundary;
        coverage.reference_decodes += 1;
        coverage.reference_suffixes += @intFromBool(decoded.fetched_suffix);
        coverage.reference_spans += decoded.output_spans;
        try checkVort(vort.BrotliSourceDecoder, allocator, bytes, plain, expected_metadata, decoded.input_read, schedule, coverage);
        try checkVort(vort.BrotliCopySourceDecoder, history, bytes, plain, expected_metadata, decoded.input_read, schedule, coverage);
        if (schedule == .uneven and plain.len != 0) {
            const stream_scratch = try allocator.alloc(u8, plain.len);
            defer allocator.free(stream_scratch);
            try checkVerified(vort.BrotliSourceDecoder, allocator, bytes, plain, decoded.input_read, stream_scratch, coverage);
            try checkVerified(vort.BrotliCopySourceDecoder, history, bytes, plain, decoded.input_read, stream_scratch, coverage);
        }
    }
}

fn checkVerified(
    comptime Decoder: type,
    storage: anytype,
    bytes: []const u8,
    plain: []const u8,
    frame_len: usize,
    stream_scratch: []u8,
    coverage: *Coverage,
) !void {
    errdefer std.log.err("Brotli verified source history={s}", .{if (Decoder == vort.BrotliSourceDecoder) "owned" else "caller"});
    var input_scratch: [257]u8 = undefined;
    var initial_output: [1024]u8 = undefined;
    const read_failure = frame_len - 1;
    var input: Input = .{ .bytes = bytes, .schedule = .uneven, .fail_at = read_failure };
    var output: Output = .{
        .expected = plain,
        .schedule = .uneven,
        .fail_at = sink_failure_at,
        .input_boundary = .{ .source = &input, .len = frame_len },
    };
    const source = input.source();
    const sink = output.sink();
    const options: Decoder.Options = .{
        .input_offset = input_offset,
        .input_len = bytes.len,
        .output_offset = output_offset,
        .decode = .{ .max_output_len = plain.len, .allow_trailing_data = true },
    };
    {
        var decoder = try Decoder.initVerified(options, storage, &input_scratch, &initial_output);
        defer decoder.deinit();
        if (decoder.pumpNextMetaBlock(source, sink)) |_| return error.VerifiedMetaBlockAllowed else |err| {
            if (err != error.InvalidStreamState) return err;
        }
        if (input.attempts != 0 or output.attempts != 0) return error.VerifiedMetaBlockProgress;

        if (decoder.pump(source, sink)) |_| return error.MissingStreamScratchRefusal else |err| {
            if (err != error.OutputTooSmall) return err;
        }
        const needed = decoder.requiredStreamScratchLen() orelse return error.MissingStreamScratchRequirement;
        const after_stage = decoder.snapshot();
        if (needed <= initial_output.len or needed > stream_scratch.len or input.failed or output.attempts != 0 or
            after_stage.output_written != 0 or after_stage.pending_output != 0)
            return error.VerifiedStreamScratchProgress;
        try decoder.replaceStreamScratch(stream_scratch);
        @memset(&initial_output, 0xa5);

        if (decoder.pump(source, sink)) |_| return error.MissingSourceFailure else |err| {
            if (err != error.SourceReadFailed) return err;
        }
        const after_read = decoder.snapshot();
        if (!input.failed or input.delivered != read_failure or output.attempts != 0 or after_read.done or
            after_read.decoded_output < random_prefix_len or after_read.output_written != 0 or after_read.pending_output != 0)
            return error.VerifiedSourceFailureProgress;
        input.fail_at = null;

        if (decoder.pump(source, sink)) |_| return error.MissingSinkFailure else |err| {
            if (err != error.SinkWriteFailed) return err;
        }
        const after_write = decoder.snapshot();
        const read_attempts = output.reads_at_first_write orelse return error.VerifiedSinkFailureProgress;
        if (!output.failed or output.written != sink_failure_at or after_write.done or
            after_write.decoded_output != plain.len or after_write.output_written != output.written or
            after_write.pending_output != plain.len - output.written or input.attempts != read_attempts)
            return error.VerifiedSinkFailureProgress;
        if (decoder.nextStream(options.decode)) return error.VerifiedUndeliveredNextStream else |err| {
            if (err != error.InvalidStreamState) return err;
        }
        output.fail_at = null;

        const result = try decoder.pump(source, sink);
        const done = decoder.snapshot();
        if (result.input_read != frame_len or result.next_input_offset != input_offset + frame_len or
            result.output_written != plain.len or result.next_output_offset != output_offset + plain.len or
            output.written != plain.len or !done.done or done.pending_output != 0 or
            input.attempts != read_attempts or input.short_reads == 0 or output.short_writes == 0)
            return error.VerifiedSourceDecodeProgress;

        const write_attempts = output.attempts;
        const repeated = try decoder.pump(source, sink);
        if (!std.meta.eql(result, repeated) or input.attempts != read_attempts or output.attempts != write_attempts)
            return error.VerifiedSourceAfterDone;
        coverage.verified_decodes += 1;
    }

    input = .{ .bytes = bytes, .schedule = .uneven, .fail_at = null };
    output = .{ .expected = plain, .schedule = .uneven, .fail_at = null };
    var strict = options;
    strict.decode.allow_trailing_data = false;
    var decoder = try Decoder.initVerified(strict, storage, &input_scratch, stream_scratch);
    defer decoder.deinit();
    if (decoder.pump(input.source(), output.sink())) |_| return error.MissingVerifiedTrailingData else |err| {
        if (err != error.TrailingData) return err;
    }
    const after_trailing = decoder.snapshot();
    if (output.attempts != 0 or after_trailing.output_written != 0 or after_trailing.pending_output != 0 or after_trailing.done)
        return error.VerifiedTrailingDataOutput;
    const read_attempts = input.attempts;
    if (decoder.pump(input.source(), output.sink())) |_| return error.MissingVerifiedTrailingData else |err| {
        if (err != error.TrailingData) return err;
    }
    if (input.attempts != read_attempts or output.attempts != 0) return error.VerifiedTrailingDataOutput;
    coverage.verified_strict_refusals += 1;
}

fn checkNextStream(
    allocator: std.mem.Allocator,
    reference: *const libbrotli.Runtime,
    take_output: TakeOutput,
    coverage: *Coverage,
) !void {
    const first_plain = "upstream Brotli stream";
    const second_plain = "a Vort stored stream follows it\n";
    const first_wire = try reference.encodeWithOptionsAlloc(allocator, first_plain, .{ .quality = 4, .lgwin = window_bits });
    defer allocator.free(first_wire);
    const second_wire = try br.encodeStoredStreamWithOptionsAlloc(allocator, second_plain, .{ .window_bits = window_bits });
    defer allocator.free(second_wire);
    const bytes = try std.mem.concat(allocator, u8, &.{ first_wire, second_wire });
    defer allocator.free(bytes);

    const first = try decodeReference(reference, take_output, bytes, first_plain, .uneven);
    if (first.input_read != first_wire.len or !first.fetched_suffix) return error.ReferenceDecodeBoundary;
    const second = try decodeReference(reference, take_output, bytes[first.input_read..], second_plain, .uneven);
    if (second.input_read != second_wire.len or second.fetched_suffix) return error.ReferenceDecodeBoundary;
    coverage.reference_decodes += 2;
    coverage.reference_suffixes += 1;
    coverage.reference_spans += first.output_spans + second.output_spans;

    const history = try allocator.alloc(u8, window_len);
    defer allocator.free(history);
    inline for (.{ false, true }) |verified| {
        inline for (.{ vort.BrotliSourceDecoder, vort.BrotliCopySourceDecoder }) |Decoder| {
            const owned = Decoder == vort.BrotliSourceDecoder;
            errdefer std.log.err("Brotli source nextStream history={s} verified={}", .{ if (owned) "owned" else "caller", verified });
            var input: Input = .{ .bytes = bytes, .schedule = .uneven, .fail_at = null };
            var output: Output = .{ .expected = first_plain ++ second_plain, .schedule = .uneven, .fail_at = null };
            const source = input.source();
            const sink = output.sink();
            var scratch: [257]u8 = undefined;
            var first_stage: [first_plain.len]u8 = undefined;
            var second_stage: [second_plain.len]u8 = undefined;
            const options: Decoder.Options = .{
                .input_offset = input_offset,
                .input_len = bytes.len,
                .output_offset = output_offset,
                .decode = .{
                    .max_output_len = first_plain.len,
                    .expected_output_len = first_plain.len,
                    .allow_trailing_data = true,
                },
            };
            var decoder = if (verified)
                try Decoder.initVerified(options, if (owned) allocator else history, &scratch, &first_stage)
            else
                try Decoder.init(options, if (owned) allocator else history, &scratch);
            defer decoder.deinit();

            const first_result = try decoder.pump(source, sink);
            if (first_result.input_read != first.input_read or first_result.next_input_offset != input_offset + first.input_read or
                first_result.output_written != first_plain.len or first_result.next_output_offset != output_offset + first_plain.len or
                output.written != first_plain.len) return error.VortSourceDecodeProgress;
            if (input.delivered != bytes.len or input.attempts != 1) return error.VortSourcePrefetch;

            try decoder.nextStream(.{
                .max_output_len = second_plain.len,
                .expected_output_len = second_plain.len,
                .allow_trailing_data = false,
            });
            const next = decoder.snapshot();
            if (next.done or next.input_read != 0 or next.decoded_output != 0 or next.output_written != 0 or
                next.pending_output != 0 or next.buffered_input != second.input_read) return error.VortSourceDecodeProgress;
            if (verified) {
                const write_attempts = output.attempts;
                if (decoder.pump(source, sink)) |_| return error.MissingStreamScratchRefusal else |err| {
                    if (err != error.OutputTooSmall) return err;
                }
                if (decoder.requiredStreamScratchLen() != second_plain.len or input.attempts != 1 or output.attempts != write_attempts or
                    !std.meta.eql(next, decoder.snapshot())) return error.VerifiedStreamScratchProgress;
                try decoder.replaceStreamScratch(&second_stage);
            }
            const second_result = try decoder.pump(source, sink);
            if (second_result.input_read != second.input_read or second_result.next_input_offset != first_result.next_input_offset + second.input_read or
                second_result.output_written != second_plain.len or second_result.next_output_offset != first_result.next_output_offset + second_plain.len or
                output.written != output.expected.len) return error.VortSourceDecodeProgress;
            if (input.delivered != bytes.len or input.attempts != 1) return error.VortSourceRefetch;
            if (verified) {
                coverage.verified_next_stream_transitions += 1;
            } else {
                coverage.vort_decodes += 2;
                coverage.vort_suffixes += 1;
                coverage.short_reads += input.short_reads;
                coverage.short_writes += output.short_writes;
                coverage.next_stream_transitions += 1;
            }
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    var reference = try openReference(&args);
    defer reference.deinit();
    const take_output = reference.decoder.lookup(TakeOutput, "BrotliDecoderTakeOutput") orelse
        return error.ReferenceUnavailable;
    const version = reference.decoder_version();
    if (version != reference.encoder_version()) return error.ReferenceVersionMismatch;

    const plaintext = try allocator.alloc(u8, payload_len);
    defer allocator.free(plaintext);
    var prng: std.Random.DefaultPrng = .init(0x73da6fa91a0f144d);
    prng.random().bytes(plaintext[0..random_prefix_len]);
    for (plaintext[random_prefix_len..], 0..) |*byte, index| byte.* = plaintext[index % 1837];

    const reference_empty = try reference.encodeWithOptionsAlloc(allocator, "", .{ .quality = 4, .lgwin = window_bits });
    defer allocator.free(reference_empty);
    const vort_empty = try br.encodeStoredStreamWithOptionsAlloc(allocator, "", .{ .window_bits = window_bits });
    defer allocator.free(vort_empty);
    const reference_wire = try reference.encodeOperationsAlloc(allocator, &.{
        .{ .flush = plaintext[0..random_prefix_len] },
        .{ .metadata = metadata },
        .{ .finish = plaintext[random_prefix_len..] },
    }, .{ .quality = 4, .lgwin = window_bits, .lgblock = window_bits });
    defer allocator.free(reference_wire);
    const vort_wire = try br.encodePlannedStreamChunksWithOptionsAlloc(allocator, &.{
        plaintext[0..random_prefix_len], plaintext[random_prefix_len..],
    }, .{ .quality = 4, .window_bits = window_bits, .metadata = metadata });
    defer allocator.free(vort_wire);

    var coverage: Coverage = .{};
    try checkFixture(allocator, &reference, take_output, "reference-empty", reference_empty, "", "", &coverage);
    try checkFixture(allocator, &reference, take_output, "vort-empty", vort_empty, "", "", &coverage);
    try checkFixture(allocator, &reference, take_output, "reference-metadata", reference_wire, plaintext, metadata, &coverage);
    try checkFixture(allocator, &reference, take_output, "vort-metadata", vort_wire, plaintext, metadata, &coverage);
    if (coverage.reference_suffixes == 0 or coverage.vort_suffixes == 0 or
        coverage.source_retries != 4 or coverage.sink_retries != 4) return error.MissingSourceDecodeCoverage;
    try checkNextStream(allocator, &reference, take_output, &coverage);
    if (coverage.verified_decodes != 4 or coverage.verified_strict_refusals != 4 or
        coverage.verified_next_stream_transitions != 2) return error.MissingVerifiedSourceDecodeCoverage;

    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try @import("source_meta_block_interop.zig").verify(allocator, &stdout.interface, &reference);
    try stdout.interface.print(
        "br_source_verified_interop=ok retry_decodes={d} strict_trailing_refusals={d} next_stream_transitions={d}\n",
        .{ coverage.verified_decodes, coverage.verified_strict_refusals, coverage.verified_next_stream_transitions },
    );
    try stdout.interface.print(
        "br_source_decode_interop=ok libbrotli={x} reference_decodes={d} vort_decodes={d} plaintext={d} " ++
            "reference_wire={d} vort_wire={d} reference_output_spans={d} reference_suffixes={d} vort_suffixes={d} " ++
            "short_reads={d} short_writes={d} source_retries={d} sink_retries={d} next_stream_transitions={d}\n",
        .{
            version,                coverage.reference_decodes,       coverage.vort_decodes,    plaintext.len,
            reference_wire.len,     vort_wire.len,                    coverage.reference_spans, coverage.reference_suffixes,
            coverage.vort_suffixes, coverage.short_reads,             coverage.short_writes,    coverage.source_retries,
            coverage.sink_retries,  coverage.next_stream_transitions,
        },
    );
    try stdout.interface.flush();
}

fn openReference(args: *std.process.Args.Iterator) !libbrotli.Runtime {
    var paths: libbrotli.Paths = .{ .encoder = "", .decoder = "", .common = "" };
    var explicit = false;
    while (args.next()) |arg| {
        const path = if (std.mem.eql(u8, arg, "--libbrotli-encoder"))
            &paths.encoder
        else if (std.mem.eql(u8, arg, "--libbrotli-decoder"))
            &paths.decoder
        else if (std.mem.eql(u8, arg, "--libbrotli-common"))
            &paths.common
        else
            return error.UnknownArgument;
        path.* = args.next() orelse return error.MissingReferencePath;
        explicit = true;
    }
    return if (explicit) libbrotli.Runtime.openPaths(paths) else libbrotli.Runtime.open();
}
