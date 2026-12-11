//! Compare a raw Deflate source decoder with libz's callback-based inflateBack.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Decoder = codec.RawDeflateSourceDecoder;

const window_bits = 15;
const window_len = 1 << window_bits;
const input_offset: u64 = (1 << 32) + 17;
const output_offset: u64 = (1 << 33) + 19;
const suffix = "\x07unconsumed raw Deflate suffix";
const source_max = 313;
const sink_max = 61;
const failure_at = window_len + 17;

const Block = enum(u2) { stored, fixed, dynamic };
const Schedule = struct { read_chunk: usize, write_chunk: usize };
const schedules = [_]Schedule{
    .{ .read_chunk = 1, .write_chunk = 1 },
    .{ .read_chunk = 211, .write_chunk = 13 },
};

const Input = struct {
    bytes: []const u8,
    chunk_size: usize,
    delivered: usize = 0,
    short_reads: usize = 0,

    fn take(self: *Input, limit: usize) []const u8 {
        const start = self.delivered;
        self.delivered += @min(limit, self.chunk_size, self.bytes.len - start);
        return self.bytes[start..self.delivered];
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        if (offset != input_offset + self.delivered or output.len > @min(source_max, self.bytes.len - self.delivered))
            return error.SourceReadFailed;
        const bytes = self.take(output.len);
        @memcpy(output[0..bytes.len], bytes);
        self.short_reads += @intFromBool(bytes.len < output.len);
        return bytes.len;
    }

    fn readBack(raw: ?*anyopaque, output: [*c][*c]u8) callconv(.c) c_uint {
        const self: *Input = @ptrCast(@alignCast(raw.?));
        const bytes = self.take(self.chunk_size);
        output.* = @constCast(bytes.ptr);
        return @intCast(bytes.len);
    }
};

const Output = struct {
    expected: []const u8,
    chunk_size: usize,
    written: usize = 0,
    short_writes: usize = 0,
    full_windows: usize = 0,
    fail_after: ?usize = null,
    failed: bool = false,

    fn write(self: *Output, bytes: []const u8) error{SinkWriteFailed}!usize {
        if (bytes.len > self.expected.len - self.written) return error.SinkWriteFailed;
        var count = @min(bytes.len, self.chunk_size);
        if (self.fail_after) |limit| {
            if (self.written == limit) {
                self.failed = true;
                return error.SinkWriteFailed;
            }
            count = @min(count, limit - self.written);
        }
        if (!std.mem.eql(u8, bytes[0..count], self.expected[self.written..][0..count]))
            return error.SinkWriteFailed;
        self.written += count;
        self.short_writes += @intFromBool(count < bytes.len);
        return count;
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        if (offset != output_offset + self.written or bytes.len > sink_max) return error.SinkWriteFailed;
        return self.write(bytes);
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }

    fn writeBack(raw: ?*anyopaque, input: [*c]u8, length: c_uint) callconv(.c) c_int {
        const self: *Output = @ptrCast(@alignCast(raw.?));
        if (length > window_len) return 1;
        var remaining = input[0..length];
        while (remaining.len != 0) {
            const count = self.write(remaining) catch return 1;
            remaining = remaining[count..];
        }
        self.full_windows += @intFromBool(length == window_len);
        return 0;
    }
};

const BackResult = struct { status: c_int, input_read: usize, next_in: [*c]const u8 };

fn inflateBack(input: *Input, output: *Output) !BackResult {
    var window: [window_len]u8 = undefined;
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateBackInit_(&stream, window_bits, &window, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateBackInit;
    const status = C.inflateBack(&stream, Input.readBack, input, Output.writeBack, output);
    const unused = stream.avail_in;
    const next_in = stream.next_in;
    if (C.inflateBackEnd(&stream) != C.Z_OK) return error.LibzInflateBackEnd;
    if (unused > input.delivered) return error.LibzInflateBackProgress;
    return .{ .status = status, .input_read = input.delivered - unused, .next_in = next_in };
}

const Counts = struct {
    cases: usize = 0,
    full_windows: usize = 0,
    back_suffix_cases: usize = 0,
    vort_suffix_cases: usize = 0,
    short_reads: usize = 0,
    short_writes: usize = 0,
    back_input_failures: usize = 0,
    back_output_failures: usize = 0,
    vort_output_retries: usize = 0,
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    const plain = try allocator.alloc(u8, 3 * window_len + 101);
    defer allocator.free(plain);
    for (plain, 0..) |*byte, i| byte.* = if (i % 4093 == 0) @truncate(i) else "abc"[i % 3];

    var counts: Counts = .{};
    try checkCase(allocator, .fixed, "", &counts);
    for (std.enums.values(Block)) |block| try checkCase(allocator, block, plain, &counts);
    if (counts.back_suffix_cases == 0 or counts.vort_suffix_cases == 0 or
        counts.short_reads == 0 or counts.short_writes == 0 or counts.full_windows < 3)
        return error.MissingSourceDecodeCoverage;
    try out.print(
        "deflate_source_decode_interop_ok zlib={s} cases={d} inflate_back_full_windows={d} " ++
            "inflate_back_suffix_cases={d} vort_suffix_cases={d} short_reads={d} short_writes={d} " ++
            "inflate_back_input_failures={d} inflate_back_output_failures={d} vort_output_retries={d}\n",
        .{
            std.mem.span(C.zlibVersion()), counts.cases,               counts.full_windows,
            counts.back_suffix_cases,      counts.vort_suffix_cases,   counts.short_reads,
            counts.short_writes,           counts.back_input_failures, counts.back_output_failures,
            counts.vort_output_retries,
        },
    );
}

fn checkCase(allocator: std.mem.Allocator, block: Block, plain: []const u8, counts: *Counts) !void {
    errdefer std.log.err("source decode differential failed block={s} plaintext_len={d}", .{ @tagName(block), plain.len });
    const wire_buffer = try allocator.alloc(u8, plain.len + 1024);
    defer allocator.free(wire_buffer);
    const wire = try encode(block, plain, wire_buffer[0 .. wire_buffer.len - suffix.len]);
    const source_bytes = wire_buffer[0 .. wire.len + suffix.len];
    @memcpy(source_bytes[wire.len..], suffix);

    for (schedules) |schedule| {
        errdefer std.log.err("source decode schedule read_chunk={d} write_chunk={d}", .{ schedule.read_chunk, schedule.write_chunk });
        var input: Input = .{ .bytes = source_bytes, .chunk_size = schedule.read_chunk };
        var output: Output = .{ .expected = plain, .chunk_size = window_len };
        const back = try inflateBack(&input, &output);
        if (back.status != C.Z_STREAM_END or back.input_read != wire.len or
            output.written != plain.len or output.full_windows != plain.len / window_len)
            return error.LibzInflateBackMismatch;
        if (input.delivered > wire.len) {
            if (back.next_in != source_bytes.ptr + wire.len) return error.LibzInflateBackUnusedInput;
            counts.back_suffix_cases += 1;
        }
        counts.full_windows += output.full_windows;
        try checkVort(source_bytes, wire.len, plain, schedule, null, counts);
        counts.cases += 1;
    }

    if (plain.len > failure_at) {
        const schedule = schedules[1];
        var input: Input = .{ .bytes = source_bytes, .chunk_size = schedule.read_chunk };
        var output: Output = .{ .expected = plain, .chunk_size = window_len, .fail_after = failure_at };
        const failed_output = try inflateBack(&input, &output);
        if (failed_output.status != C.Z_BUF_ERROR or failed_output.next_in == null or
            !output.failed or output.written != failure_at)
            return error.LibzInflateBackOutputFailure;
        counts.back_output_failures += 1;

        input = .{ .bytes = wire[0 .. wire.len / 2], .chunk_size = schedule.read_chunk };
        output = .{ .expected = plain, .chunk_size = window_len };
        const failed_input = try inflateBack(&input, &output);
        if (failed_input.status != C.Z_BUF_ERROR or failed_input.next_in != null or
            failed_input.input_read != input.bytes.len)
            return error.LibzInflateBackInputFailure;
        counts.back_input_failures += 1;
        try checkVort(source_bytes, wire.len, plain, schedule, failure_at, counts);
    }
}

fn encode(block: Block, plain: []const u8, buffer: []u8) ![]u8 {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    const level: c_int = if (block == .stored) 0 else 6;
    const strategy = if (block == .fixed) C.Z_FIXED else C.Z_DEFAULT_STRATEGY;
    if (C.deflateInit2_(&stream, level, C.Z_DEFLATED, reference.bits(.raw), 8, strategy, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&stream);
    stream.next_in = @constCast(plain.ptr);
    stream.avail_in = @intCast(plain.len);
    stream.next_out = buffer.ptr;
    stream.avail_out = @intCast(buffer.len);
    if (C.deflate(&stream, C.Z_FINISH) != C.Z_STREAM_END or stream.total_in != plain.len)
        return error.LibzDeflate;
    const wire = buffer[0..stream.total_out];
    if (wire.len == 0 or (wire[0] >> 1) & 3 != @intFromEnum(block))
        return error.UnexpectedReferenceBlockType;
    return wire;
}

fn checkVort(source_bytes: []const u8, wire_len: usize, plain: []const u8, schedule: Schedule, fail_after: ?usize, counts: *Counts) !void {
    var input: Input = .{ .bytes = source_bytes, .chunk_size = schedule.read_chunk };
    var output: Output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_after = fail_after };
    var history: [window_len]u8 = undefined;
    var scratch: [509]u8 = undefined;
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .input_len = source_bytes.len,
        .output_offset = output_offset,
        .max_output_len = plain.len,
        .expected_output_len = plain.len,
    }, &history, &scratch);
    if (fail_after) |limit| {
        if (pump(&decoder, &input, &output)) |_| {
            return error.MissingVortSinkFailure;
        } else |err| {
            if (err != error.SinkWriteFailed) return err;
        }
        if (!output.failed or output.written != limit) return error.VortSinkFailureProgress;
        output.fail_after = null;
        counts.vort_output_retries += 1;
    }
    const result = try pump(&decoder, &input, &output);
    if (result.input_read != wire_len or result.next_input_offset != input_offset + wire_len or
        result.output_written != plain.len or result.next_output_offset != output_offset + plain.len or
        output.written != plain.len)
        return error.VortSourceDecodeProgress;
    counts.vort_suffix_cases += @intFromBool(input.delivered > wire_len);
    counts.short_reads += input.short_reads;
    counts.short_writes += output.short_writes;
}

fn pump(decoder: *Decoder, input: *Input, output: *Output) Decoder.Error!Decoder.Result {
    return decoder.pump(.{
        .context = input,
        .len = input_offset + input.bytes.len + 1,
        .read_at = Input.readAt,
        .max_read_size = source_max,
    }, .{
        .context = output,
        .write_at = Output.writeAt,
        .set_len = Output.setLen,
        .max_write_size = sink_max,
    });
}
