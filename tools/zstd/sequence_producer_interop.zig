//! Cross-decode streaming frames produced by Vort and libzstd 1.6.0 callbacks.
const std = @import("std");
const zstd = @import("vort").zstd;
const libzstd = @import("libzstd_runtime.zig");

const reference_version = "1.6.0";
const block_size = 1024;
const window_log = 11;
const input_chunk_size = 377;
const output_chunk_size = 13;
const period = 6;
const first_block = "abcXYZ" ** 170 ++ "TAIL";
const second_block = "pqrUVW" ** 170 ++ "STOP";
const last_block = "ghiRST" ** 73 ++ "done!";
const plain = first_block ++ second_block ++ last_block;
const block_count = (plain.len + block_size - 1) / block_size;

const Producer = struct {
    const sequences_per_block = 2;
    const Plan = [sequences_per_block]zstd.ExternalSequence;
    const Progress = struct {
        calls: usize = 0,
        covered_bytes: usize = 0,
        plans: usize = 0,
        failures: usize = 0,
        invalid_input: bool = false,
    };

    fail_middle_block: bool = false,
    progress: Progress = .{},

    fn plan(self: *Producer, block: []const u8, window_size: usize) ?Plan {
        self.progress.calls += 1;
        const start = self.progress.covered_bytes;
        const end = @min(plain.len, start + block_size);
        if (start == end or !std.mem.eql(u8, block, plain[start..end]) or window_size < period) {
            self.progress.invalid_input = true;
            return null;
        }
        self.progress.covered_bytes = end;
        if (self.fail_middle_block and start == block_size) {
            self.progress.failures += 1;
            return null;
        }

        // Both producers use a block-local match followed by trailing literals.
        var match_end: usize = period;
        while (match_end < block.len and block[match_end] == block[match_end - period]) : (match_end += 1) {}
        const match_len = match_end - period;
        if (match_len < 3 or match_end == block.len) {
            self.progress.invalid_input = true;
            return null;
        }
        self.progress.plans += 1;
        return .{
            .{ .literal_len = period, .match_len = match_len, .offset = period },
            .{ .literal_len = block.len - match_end },
        };
    }

    fn vort(context: ?*anyopaque, input: zstd.SequenceProducerInput, output: []zstd.ExternalSequence) ?usize {
        const self: *Producer = @ptrCast(@alignCast(context.?));
        if (input.frame_offset != self.progress.covered_bytes or
            input.last != (self.progress.covered_bytes + input.block.len == plain.len) or
            output.len < sequences_per_block)
        {
            self.progress.invalid_input = true;
            return null;
        }
        const sequences = self.plan(input.block, @intCast(input.window_size)) orelse return null;
        @memcpy(output[0..sequences.len], &sequences);
        return sequences.len;
    }

    fn reference(context: ?*anyopaque, output: [*]libzstd.Sequence, capacity: usize, source: ?[*]const u8, size: usize, _: ?[*]const u8, dictionary_size: usize, _: c_int, window_size: usize) callconv(.c) usize {
        const self: *Producer = @ptrCast(@alignCast(context.?));
        const producer_error = std.math.maxInt(usize); // ZSTD_SEQUENCE_PRODUCER_ERROR
        if (source == null or dictionary_size != 0 or capacity < sequences_per_block) {
            self.progress.invalid_input = true;
            return producer_error;
        }
        const sequences = self.plan(source.?[0..size], window_size) orelse return producer_error;
        for (output[0..sequences.len], sequences) |*result, sequence| {
            result.* = .{
                .offset = @intCast(sequence.offset),
                .literal_length = @intCast(sequence.literal_len),
                .match_length = @intCast(sequence.match_len),
            };
        }
        return sequences.len;
    }
};

const Reference = struct {
    const RegisterFn = *const fn (?*anyopaque, ?*anyopaque, ?*const @TypeOf(Producer.reference)) callconv(.c) void;
    const GetErrorCodeFn = *const fn (usize) callconv(.c) c_int;
    const sequence_producer_failed = 106;

    // Reuse the runtime's buffer types for ZSTD_compressStream2.
    const stream_params = @typeInfo(std.meta.Child(@FieldType(libzstd.Runtime, "compress_stream2"))).@"fn".params;
    const OutBuffer = std.meta.Child(stream_params[1].type.?);
    const InBuffer = std.meta.Child(stream_params[2].type.?);
    const Directive = enum(c_int) { continuing = 0, end = 2 };

    // Experimental parameter numbers come from zstd.h in libzstd 1.6.0.
    const Parameter = enum(c_int) {
        window_log = 101,
        min_match = 105,
        long_distance_matching = 160,
        content_size = 200,
        checksum = 201,
        validate_sequences = 1009,
        producer_fallback = 1014,
        max_block_size = 1015,
    };

    runtime: *const libzstd.Runtime,
    register: RegisterFn,
    get_error_code: GetErrorCodeFn,

    fn init(runtime: *libzstd.Runtime) !Reference {
        return .{
            .runtime = runtime,
            .register = runtime.library.lookup(RegisterFn, "ZSTD_registerSequenceProducer") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCodeFn, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
        };
    }

    fn setParameter(self: Reference, context: *anyopaque, parameter: Parameter, value: c_int) !void {
        const status = self.runtime.cctx_set_parameter(context, @intFromEnum(parameter), value);
        if (self.runtime.is_error(status) != 0) {
            std.debug.print("libzstd rejected {s}={d} (error {d})\n", .{ @tagName(parameter), value, self.get_error_code(status) });
            return error.ReferenceParameterRejected;
        }
    }

    fn encodeAlloc(self: Reference, allocator: std.mem.Allocator, producer: *Producer, fallback: bool) ![]u8 {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        defer _ = self.runtime.free_cctx(context);
        try self.setParameter(context, .window_log, window_log);
        try self.setParameter(context, .min_match, 3);
        try self.setParameter(context, .long_distance_matching, 2); // ZSTD_ps_disable
        try self.setParameter(context, .content_size, 0);
        try self.setParameter(context, .checksum, 1);
        try self.setParameter(context, .validate_sequences, 1);
        try self.setParameter(context, .producer_fallback, @intFromBool(fallback));
        try self.setParameter(context, .max_block_size, block_size);
        self.register(context, producer, Producer.reference);

        var wire: std.ArrayList(u8) = .empty;
        errdefer wire.deinit(allocator);
        var offset: usize = 0;
        while (offset < plain.len) {
            const chunk = plain[offset..@min(plain.len, offset + input_chunk_size)];
            var input: InBuffer = .{ .src = chunk.ptr, .size = chunk.len, .pos = 0 };
            while (input.pos < input.size) _ = try self.step(allocator, context, &wire, &input, .continuing);
            offset += input.pos;
        }
        var empty: InBuffer = .{ .src = null, .size = 0, .pos = 0 };
        while (try self.step(allocator, context, &wire, &empty, .end) != 0) {}
        return wire.toOwnedSlice(allocator);
    }

    fn step(self: Reference, allocator: std.mem.Allocator, context: *anyopaque, wire: *std.ArrayList(u8), input: *InBuffer, directive: Directive) !usize {
        var buffer: [output_chunk_size]u8 = undefined;
        var output: OutBuffer = .{ .dst = &buffer, .size = buffer.len, .pos = 0 };
        const previous_pos = input.pos;
        const remaining = self.runtime.compress_stream2(context, &output, input, @intFromEnum(directive));
        if (self.runtime.is_error(remaining) != 0) {
            const code = self.get_error_code(remaining);
            if (code == sequence_producer_failed) return error.ReferenceSequenceProducerFailed;
            std.debug.print("ZSTD_compressStream2 failed (error {d})\n", .{code});
            return error.ReferenceEncodeFailed;
        }
        if (output.pos == 0 and input.pos == previous_pos and (input.pos < input.size or (directive == .end and remaining != 0)))
            return error.ReferenceEncodeStalled;
        try wire.appendSlice(allocator, buffer[0..output.pos]);
        return remaining;
    }
};

fn encodeVort(allocator: std.mem.Allocator, input: []const u8, producer: zstd.SequenceProducer, dictionary: ?zstd.NativeDictionary) ![]u8 {
    const options: zstd.NativeFrameOptions = .{
        .block_size_max = block_size,
        .window_log = window_log,
        .include_content_size = false,
        .content_checksum = true,
    };
    var encoder = if (dictionary) |dict|
        try zstd.NativeIncrementalFrameEncoder.initWithPresetDictionary(allocator, options, dict)
    else
        try zstd.NativeIncrementalFrameEncoder.init(allocator, options);
    defer encoder.deinit();
    try encoder.setSequenceProducer(producer);

    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    var buffer: [output_chunk_size]u8 = undefined;
    var offset: usize = 0;
    while (offset < input.len) {
        const end = @min(input.len, offset + input_chunk_size);
        while (offset < end) {
            const result = try encoder.step(input[offset..end], &buffer);
            if (result.status == .done) return error.UnexpectedFrameEnd;
            if (result.progress.input_read == 0 and result.progress.output_written == 0) return error.VortEncodeStalled;
            offset += result.progress.input_read;
            try wire.appendSlice(allocator, buffer[0..result.progress.output_written]);
        }
    }
    encoder.finish();
    while (true) {
        const result = try encoder.step(&.{}, &buffer);
        try wire.appendSlice(allocator, buffer[0..result.progress.output_written]);
        if (result.status == .done) return wire.toOwnedSlice(allocator);
        if (result.progress.output_written == 0) return error.VortEncodeStalled;
    }
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const flag = args.next() orelse return error.MissingReferenceLibrary;
    if (!std.mem.eql(u8, flag, "--libzstd")) return error.UnknownArgument;
    const library_path = args.next() orelse return error.MissingReferenceLibrary;
    if (args.next() != null) return error.UnknownArgument;

    var runtime = try libzstd.Runtime.openPath(library_path);
    defer runtime.deinit();
    if (!std.mem.eql(u8, runtime.version(), reference_version)) {
        std.debug.print("Expected libzstd {s}, loaded {s} from {s}\n", .{ reference_version, runtime.version(), library_path });
        return error.ReferenceVersionMismatch;
    }
    const reference = try Reference.init(&runtime);
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const out = &stdout.interface;
    try out.print("libzstd={s} path={s}\n", .{ runtime.version(), library_path });
    try out.flush();

    try verifyRoundTrip(allocator, out, reference, false);
    try verifyRejection(allocator, out, reference);
    try verifyRoundTrip(allocator, out, reference, true);
    try verifyDictionaryHistory(allocator, out, runtime);
    try @import("sequence_producer_schedule.zig").verify(allocator, out, runtime);
}

fn verifyRoundTrip(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference, fallback: bool) !void {
    var vort_producer: Producer = .{ .fail_middle_block = fallback };
    var reference_producer = vort_producer;
    const vort_wire = try encodeVort(allocator, plain, .{ .context = &vort_producer, .produce = Producer.vort, .fallback_on_failure = fallback }, null);
    defer allocator.free(vort_wire);
    const reference_wire = try reference.encodeAlloc(allocator, &reference_producer, fallback);
    defer allocator.free(reference_wire);

    const failures: usize = @intFromBool(fallback);
    const expected: Producer.Progress = .{ .calls = block_count, .covered_bytes = plain.len, .plans = block_count - failures, .failures = failures };
    try std.testing.expectEqual(expected, vort_producer.progress);
    try std.testing.expectEqual(expected, reference_producer.progress);
    try verifyFrame(vort_wire);
    try verifyFrame(reference_wire);

    var reference_plain: [plain.len]u8 = undefined;
    try reference.runtime.decode(vort_wire, &reference_plain);
    try std.testing.expectEqualSlices(u8, plain, &reference_plain);
    const vort_plain = try zstd.decodeFrameAllocWithOptions(allocator, reference_wire, .{
        .expected_output_len = plain.len,
        .max_block_size = block_size,
    });
    defer allocator.free(vort_plain);
    try std.testing.expectEqualSlices(u8, plain, vort_plain);

    try out.print("case={s} input_bytes={d} callbacks_per_codec={d} plans_per_codec={d} fallback_blocks_per_codec={d} vort_bytes={d} libzstd_bytes={d}\n", .{
        if (fallback) "middle_block_fallback" else "producer_only", plain.len, expected.calls, expected.plans, expected.failures, vort_wire.len, reference_wire.len,
    });
    try out.flush();
}

fn verifyDictionaryHistory(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: libzstd.Runtime) !void {
    const fixture = struct {
        const preset = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!?";
        const second = preset ++ first_block[0 .. block_size - preset.len];
        const input = first_block ++ second;

        fn produce(context: ?*anyopaque, block: zstd.SequenceProducerInput, output: []zstd.ExternalSequence) ?usize {
            const calls: *usize = @ptrCast(@alignCast(context.?));
            calls.* += 1;
            if (output.len == 0 or !std.mem.eql(u8, block.dictionary, preset)) return null;
            if (calls.* == 1 and !block.last and block.frame_offset == 0 and block.history.len == 0) {
                output[0] = .{ .literal_len = block.block.len };
            } else if (calls.* == 2 and block.last and block.frame_offset == block_size and std.mem.eql(u8, block.history, first_block)) {
                output[0] = .{ .match_len = block_size, .offset = preset.len + block_size };
            } else return null;
            return 1;
        }
    };
    var calls: usize = 0;
    const dictionary = zstd.NativeDictionary.initRawContent(fixture.preset);
    const wire = try encodeVort(allocator, fixture.input, .{ .context = &calls, .produce = fixture.produce }, dictionary);
    defer allocator.free(wire);
    try std.testing.expectEqual(@as(usize, 2), calls);
    const first = try zstd.inspectNativeFrameFirstBlock(wire);
    const final = try zstd.inspectNativeFrameBlockAt(wire, first.next_header_offset);
    const modes = try zstd.inspectNativeFrameBlockSequenceModesWithDictionary(wire, final, dictionary);
    try std.testing.expect(final.last);
    try std.testing.expectEqual(@as(usize, 1), modes.sequence_count);
    var decoded: [fixture.input.len]u8 = undefined;
    try std.testing.expectError(error.ReferenceDecodeFailed, runtime.decode(wire, &decoded));
    try runtime.decodeUsingDict(wire, &decoded, fixture.preset);
    try std.testing.expectEqualSlices(u8, fixture.input, &decoded);
    try out.print("case=dictionary_into_history input_bytes={d} callbacks={d} vort_bytes={d} decoded_by=libzstd\n", .{ fixture.input.len, calls, wire.len });
    try out.flush();
}

fn verifyFrame(wire: []const u8) !void {
    var blocks = try zstd.iterateNativeFrameBlocks(wire);
    try std.testing.expect(blocks.header.has_checksum);
    try std.testing.expectEqual(@as(?u64, null), blocks.header.content_size);
    var compressed_blocks: usize = 0;
    while (try blocks.next()) |block| {
        try std.testing.expectEqual(.compressed, block.block_type);
        compressed_blocks += 1;
    }
    try std.testing.expectEqual(block_count, compressed_blocks);
    try std.testing.expectEqual(wire.len, blocks.next_header_offset);
}

fn verifyRejection(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference) !void {
    var vort_producer: Producer = .{ .fail_middle_block = true };
    var reference_producer = vort_producer;
    try expectRejected(allocator, error.InvalidBlockPlan, encodeVort(allocator, plain, .{ .context = &vort_producer, .produce = Producer.vort }, null));
    try expectRejected(allocator, error.ReferenceSequenceProducerFailed, reference.encodeAlloc(allocator, &reference_producer, false));
    const expected: Producer.Progress = .{ .calls = 2, .covered_bytes = 2 * block_size, .plans = 1, .failures = 1 };
    try std.testing.expectEqual(expected, vort_producer.progress);
    try std.testing.expectEqual(expected, reference_producer.progress);
    try out.print("case=middle_block_rejected callbacks_per_codec={d} rejected_by=vort,libzstd\n", .{expected.calls});
    try out.flush();
}

fn expectRejected(allocator: std.mem.Allocator, expected: anyerror, result: anyerror![]u8) !void {
    if (result) |wire| {
        allocator.free(wire);
        return error.UnexpectedSuccessfulEncode;
    } else |actual| {
        try std.testing.expectEqual(expected, actual);
    }
}
