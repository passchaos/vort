//! Compare raw Deflate append streams with zlib's deflatePrime.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const RawDecoder = codec.RawDeflateIncrementalFixedLiteralDecoder;

const input_chunk = 2;
const output_chunk = 1;
const prefix_literals = [_]u8{ 144, 145, 146, 147, 148, 149, 150 };
const suffix_literals = "ABCDEF";

const Prefix = struct {
    bits: u80 = 0b010,
    bit_len: usize = 3,
    literal_count: usize,

    fn endingAt(tail_bits: usize) Prefix {
        // BFINAL=0, BTYPE=fixed. Each distinct literal here has a nine-bit
        // code, and the seven zero bits of the end-of-block code close it.
        var prefix: Prefix = .{ .literal_count = (tail_bits + 6) % 8 };
        for (prefix_literals[0..prefix.literal_count], 0..) |_, i| {
            const canonical: u9 = 0x190 + @as(u9, @intCast(i));
            prefix.bits |= @as(u80, @bitReverse(canonical)) << @intCast(prefix.bit_len);
            prefix.bit_len += 9;
        }
        prefix.bit_len += 7;
        return prefix;
    }
};

const PrimeMode = enum { tail, whole_prefix };
const PrimeCall = struct { count: u5, value: u16 };

const PrimePlan = struct {
    external: []const u8,
    bit_len: usize,
    calls: [7]PrimeCall = undefined,
    call_count: usize = 0,

    fn init(prefix: Prefix, bytes: *const [10]u8, mode: PrimeMode) PrimePlan {
        // In the append case the caller keeps the complete bytes of the old
        // block. Whole-prefix mode also feeds those bytes through deflatePrime.
        const external_len = if (mode == .tail) prefix.bit_len / 8 else 0;
        var offset = external_len * 8;
        var plan: PrimePlan = .{ .external = bytes[0..external_len], .bit_len = prefix.bit_len - offset };
        plan.add(0, 0xffff);
        while (offset < prefix.bit_len) {
            // Start the multi-call case with a split byte, so subsequent
            // 16-bit calls must assemble bytes around retained partial bits.
            const max_bits: usize = if (mode == .whole_prefix and offset == 0) 3 else 16;
            const count: u5 = @intCast(@min(max_bits, prefix.bit_len - offset));
            const value: u16 = @truncate(prefix.bits >> @intCast(offset));
            const unused: u16 = @truncate(@as(u32, 0xffff) << count);
            plan.add(count, value | unused);
            offset += count;
        }
        return plan;
    }

    fn add(plan: *PrimePlan, count: u5, value: u16) void {
        plan.calls[plan.call_count] = .{ .count = count, .value = value };
        plan.call_count += 1;
    }
};

pub fn main(init: std.process.Init) !void {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    var buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    if (args.next()) |arg| {
        if (args.next() != null) return error.UnknownArgument;
        if (std.mem.eql(u8, arg, "--retry-schedules")) {
            try @import("encoder_retry_schedule.zig").verify(init.gpa, &stdout.interface);
        } else if (std.mem.eql(u8, arg, "--encoder-history")) {
            try @import("encoder_history_interop.zig").verify(init.gpa, &stdout.interface);
        } else if (std.mem.eql(u8, arg, "--stream-dictionary")) {
            try @import("stream_dictionary_interop.zig").verify(init.gpa, &stdout.interface);
        } else if (std.mem.eql(u8, arg, "--source-decode")) {
            try @import("source_decode_interop.zig").verify(init.gpa, &stdout.interface);
        } else if (std.mem.eql(u8, arg, "--wrapped-source-decode")) {
            try @import("wrapped_source_decode_interop.zig").verify(init.gpa, &stdout.interface);
            try @import("source_header_events_interop.zig").verify(init.gpa, &stdout.interface);
        } else return error.UnknownArgument;
        return stdout.interface.flush();
    }
    var history: [RawDecoder.required_history_len]u8 = undefined;
    var streams_each_way: usize = 0;
    var exact_fixed_wires: usize = 0;
    for (0..8) |tail_bits| {
        const prefix = Prefix.endingAt(tail_bits);
        var bytes: [10]u8 = undefined;
        std.mem.writeInt(u80, &bytes, prefix.bits, .little);
        for (std.enums.values(PrimeMode)) |mode| {
            const plan = PrimePlan.init(prefix, &bytes, mode);
            for ([_][]const u8{ "", suffix_literals }) |suffix| {
                var expected: [prefix_literals.len + suffix_literals.len]u8 = undefined;
                @memcpy(expected[0..prefix.literal_count], prefix_literals[0..prefix.literal_count]);
                @memcpy(expected[prefix.literal_count..][0..suffix.len], suffix);
                const plain = expected[0 .. prefix.literal_count + suffix.len];
                inline for (.{
                    .{ codec.RawDeflateIncrementalStoredEncoder, 0, C.Z_DEFAULT_STRATEGY },
                    .{ codec.RawDeflateIncrementalFixedEncoder, 6, C.Z_FIXED },
                    .{ codec.RawDeflateIncrementalBestEncoder, 6, C.Z_DEFAULT_STRATEGY },
                }) |row| {
                    checkCase(row[0], row[1], row[2], init.gpa, &history, plan, suffix, plain) catch |err| {
                        std.log.err("tail_bits={d} mode={s} suffix_len={d} encoder={s}", .{ tail_bits, @tagName(mode), suffix.len, @typeName(row[0]) });
                        return err;
                    };
                    streams_each_way += 1;
                    exact_fixed_wires += @intFromBool(row[0] == codec.RawDeflateIncrementalFixedEncoder);
                }
            }
        }
    }
    try stdout.interface.print(
        "deflate_prime_bits_interop_ok zlib={s} alignments=8 streams_each_way={d} exact_fixed_wires={d} input_chunk={d} output_chunk={d}\n",
        .{ std.mem.span(C.zlibVersion()), streams_each_way, exact_fixed_wires, input_chunk, output_chunk },
    );
    try stdout.interface.flush();
}

fn checkCase(comptime Encoder: type, level: c_int, strategy: c_int, allocator: std.mem.Allocator, history: []u8, plan: PrimePlan, suffix: []const u8, plain: []const u8) !void {
    const reference_wire = try encodeReference(allocator, plan, suffix, level, strategy);
    defer allocator.free(reference_wire);
    try decodeVort(history, reference_wire, plain);

    const vort_wire = try encodeVort(Encoder, allocator, plan, suffix);
    defer allocator.free(vort_wire);
    try decodeReference(vort_wire, plain);

    // The final fixed block is empty or consists of six distinct literals.
    if (Encoder == codec.RawDeflateIncrementalFixedEncoder and !std.mem.eql(u8, reference_wire, vort_wire))
        return error.FixedWireMismatch;
}

fn encodeReference(allocator: std.mem.Allocator, plan: PrimePlan, suffix: []const u8, level: c_int, strategy: c_int) ![]u8 {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&stream, level, C.Z_DEFLATED, reference.bits(.raw), 8, strategy, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&stream);
    for (plan.calls[0..plan.call_count]) |call| {
        if (C.deflatePrime(&stream, call.count, call.value) != C.Z_OK) return error.LibzDeflatePrime;
    }
    var pending: c_uint = 0;
    var bits: c_int = 0;
    if (C.deflatePending(&stream, &pending, &bits) != C.Z_OK or pending != plan.bit_len / 8 or bits != @as(c_int, @intCast(plan.bit_len % 8)))
        return error.LibzPrimeState;

    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    try wire.appendSlice(allocator, plan.external);
    var consumed: usize = 0;
    while (true) {
        const input = suffix[consumed..][0..@min(input_chunk, suffix.len - consumed)];
        var output: [output_chunk]u8 = undefined;
        stream.next_in = @constCast(input.ptr);
        stream.avail_in = @intCast(input.len);
        stream.next_out = &output;
        stream.avail_out = output.len;
        const status = C.deflate(&stream, if (input.len == 0) C.Z_FINISH else C.Z_NO_FLUSH);
        const read = input.len - stream.avail_in;
        const written = output.len - stream.avail_out;
        consumed += read;
        try wire.appendSlice(allocator, output[0..written]);
        if (status == C.Z_STREAM_END) {
            if (consumed != suffix.len or stream.total_in != consumed or stream.total_out != wire.items.len - plan.external.len)
                return error.LibzDeflateProgress;
            return wire.toOwnedSlice(allocator);
        }
        if (status != C.Z_OK or (read == 0 and written == 0)) return error.LibzDeflate;
    }
}

fn encodeVort(comptime Encoder: type, allocator: std.mem.Allocator, plan: PrimePlan, suffix: []const u8) ![]u8 {
    var encoder = Encoder.initExactSize(allocator, .{}, suffix.len);
    defer encoder.deinit();
    for (plan.calls[0..plan.call_count]) |call| try encoder.primeBits(call.count, call.value);
    const primed = encoder.snapshot();
    if (primed.input_read != 0 or primed.output_written != 0 or primed.pending_output != plan.bit_len / 8 or primed.pending_bits != plan.bit_len % 8)
        return error.VortPrimeState;

    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    try wire.appendSlice(allocator, plan.external);
    var consumed: usize = 0;
    while (true) {
        const input = suffix[consumed..][0..@min(input_chunk, suffix.len - consumed)];
        if (input.len == 0) encoder.finish();
        var output: [output_chunk]u8 = undefined;
        const step = try encoder.step(input, &output);
        const read = step.progress.input_read;
        const written = step.progress.output_written;
        if (read > input.len or written > output.len) return error.VortDeflateProgress;
        consumed += read;
        try wire.appendSlice(allocator, output[0..written]);
        if (step.status == .done) {
            const state = encoder.snapshot();
            if (consumed != suffix.len or state.input_read != consumed or state.output_written != wire.items.len - plan.external.len)
                return error.VortDeflateProgress;
            return wire.toOwnedSlice(allocator);
        }
        if (read == 0 and written == 0) return error.VortDeflateNoProgress;
    }
}

fn decodeVort(history: []u8, wire: []const u8, plain: []const u8) !void {
    var decoder = try RawDecoder.initWithHistory(.{ .expected_output_len = plain.len, .max_output_len = plain.len }, history);
    var consumed: usize = 0;
    var produced: usize = 0;
    while (true) {
        const input = wire[consumed..][0..@min(input_chunk, wire.len - consumed)];
        var output: [output_chunk]u8 = undefined;
        const step = try decoder.step(input, &output);
        const read = step.progress.input_read;
        const written = step.progress.output_written;
        if (read > input.len or written > output.len or written > plain.len - produced)
            return error.VortInflateProgress;
        if (!std.mem.eql(u8, output[0..written], plain[produced..][0..written])) return error.VortPlaintext;
        consumed += read;
        produced += written;
        if (step.status == .done) {
            if (consumed != wire.len or produced != plain.len) return error.VortInflateProgress;
            try decoder.finish();
            return;
        }
        if (read == 0 and written == 0) return error.VortInflateNoProgress;
    }
}

fn decodeReference(wire: []const u8, plain: []const u8) !void {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&stream);
    var consumed: usize = 0;
    var produced: usize = 0;
    while (true) {
        const input = wire[consumed..][0..@min(input_chunk, wire.len - consumed)];
        var output: [output_chunk]u8 = undefined;
        stream.next_in = @constCast(input.ptr);
        stream.avail_in = @intCast(input.len);
        stream.next_out = &output;
        stream.avail_out = output.len;
        const status = C.inflate(&stream, C.Z_NO_FLUSH);
        if (status != C.Z_OK and status != C.Z_STREAM_END) return error.LibzInflate;
        const read = input.len - stream.avail_in;
        const written = output.len - stream.avail_out;
        if (written > plain.len - produced) return error.LibzInflateProgress;
        if (!std.mem.eql(u8, output[0..written], plain[produced..][0..written])) return error.LibzPlaintext;
        consumed += read;
        produced += written;
        if (status == C.Z_STREAM_END) {
            if (consumed != wire.len or produced != plain.len or stream.total_in != consumed or stream.total_out != produced)
                return error.LibzInflateProgress;
            return;
        }
        if (read == 0 and written == 0) return error.LibzInflateNoProgress;
    }
}
