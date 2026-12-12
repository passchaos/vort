//! Cross-decode source encoder output at flush and finish boundaries with libzstd.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;

const input_base: u64 = 0x1_0000_004b;
const output_base: u64 = 0x2_0000_012d;
const block_len = 4096;
const prefix_len = 2 * block_len + 277;
const first_len = prefix_len + 3377;
const second_len = block_len + 129;
const read_fault_at = 811;

const Source = struct {
    bytes: []const u8,
    end: usize,
    pos: usize = 0,
    calls: usize = 0,
    short_reads: usize = 0,
    fail_at: ?usize = read_fault_at,
    blocked: bool = false,

    const max_request = 293;

    fn view(self: *Source) vort.ByteSource {
        return .{ .context = self, .len = input_base + self.bytes.len, .read_at = readAt, .max_read_size = max_request };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (self.blocked or offset != input_base + self.pos or output.len == 0 or
            output.len > @min(max_request, self.end - self.pos)) return error.SourceReadFailed;
        var amount = @min(173, output.len);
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
    source: *Source,
    bytes: []u8,
    pos: usize = 0,
    calls: usize = 0,
    short_writes: usize = 0,
    fail_at: ?usize = null,
    retry_end: ?usize = null,
    committed: ?u64 = null,

    const max_request = 37;

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = max_request };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (offset != output_base + self.pos or input.len == 0 or
            input.len > @min(max_request, self.bytes.len - self.pos)) return error.SinkWriteFailed;
        var amount = @min(17, input.len);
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
        if (self.retry_end) |retry_end| {
            if (end >= retry_end) {
                self.source.blocked = false;
                self.retry_end = null;
            }
        }
        return amount;
    }

    fn setLen(raw: *anyopaque, length: u64) error{SinkWriteFailed}!void {
        const self: *Sink = @ptrCast(@alignCast(raw));
        if (self.committed != null or length != output_base + self.pos) return error.SinkWriteFailed;
        self.committed = length;
    }
};

const Reference = struct {
    const In = extern struct { src: [*]const u8, size: usize, pos: usize };
    const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
    const DecompressStream = *const fn (*anyopaque, *Out, *In) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const GetFrameContentSize = *const fn ([*]const u8, usize) callconv(.c) c_ulonglong;
    const checksum_wrong = 22; // ZSTD_error_checksum_wrong in zstd_errors.h.
    const content_size_unknown = std.math.maxInt(c_ulonglong); // ZSTD_CONTENTSIZE_UNKNOWN.

    runtime: *Runtime,
    decompress: DecompressStream,
    get_error_code: GetErrorCode,
    content_size: GetFrameContentSize,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .decompress = runtime.library.lookup(DecompressStream, "ZSTD_decompressStream") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
            .content_size = runtime.library.lookup(GetFrameContentSize, "ZSTD_getFrameContentSize") orelse return error.ReferenceUnavailable,
        };
    }

    fn verifyChecksum(self: Reference, wire: []u8, plain: []const u8) !void {
        var stream = try Stream.init(self);
        defer stream.deinit();
        wire[wire.len - 1] ^= 0x80;
        defer wire[wire.len - 1] ^= 0x80;
        try expectError(error.ChecksumMismatch, stream.check(wire, plain, .finish));
    }

    const Stream = struct {
        reference: Reference,
        context: *anyopaque,
        consumed: usize = 0,
        written: usize = 0,

        fn init(reference: Reference) !Stream {
            return .{
                .reference = reference,
                .context = reference.runtime.create_dctx() orelse return error.ReferenceUnavailable,
            };
        }

        fn deinit(self: Stream) void {
            _ = self.reference.runtime.free_dctx(self.context);
        }

        fn check(self: *Stream, wire: []const u8, plain: []const u8, boundary: enum { flush, finish }) !void {
            var in: In = .{ .src = wire.ptr, .size = wire.len, .pos = self.consumed };
            var output: [257]u8 = undefined;
            while (true) {
                const before = in.pos;
                var out: Out = .{ .dst = &output, .size = output.len };
                const status = self.reference.decompress(self.context, &out, &in);
                if (self.reference.runtime.is_error(status) != 0) {
                    if (self.reference.get_error_code(status) == checksum_wrong) return error.ChecksumMismatch;
                    return error.ReferenceDecodeFailed;
                }
                if (out.pos > plain.len - self.written) return error.ReferenceSizeMismatch;
                const end = self.written + out.pos;
                try expectEqualSlices(u8, plain[self.written..end], output[0..out.pos]);
                self.written = end;
                if (status == 0) {
                    try expectEqual(.finish, boundary);
                    break;
                }
                if (in.pos == in.size and out.pos < output.len) {
                    try expectEqual(.flush, boundary);
                    break;
                }
                if (before == in.pos and out.pos == 0) return error.ReferenceDecodeStalled;
            }
            try expectEqual(wire.len, in.pos);
            try expectEqual(plain.len, self.written);
            self.consumed = in.pos;
        }
    };
};

fn expectDrained(encoder: *const zstd.SourceEncoder, sink: *const Sink, input_read: usize, frames: u64, done: bool) !void {
    const snapshot = encoder.snapshot();
    try expectEqual(input_read, snapshot.input_read);
    try expectEqual(sink.pos, snapshot.encoded_output);
    try expectEqual(sink.pos, snapshot.output_written);
    try expectEqual(0, snapshot.buffered_input);
    try expectEqual(0, snapshot.pending_output);
    try expectEqual(frames, snapshot.frame_count);
    try expectEqual(done, snapshot.done);
    try expectEqual(@as(?u64, null), sink.committed);
}

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, runtime: *Runtime) !void {
    const plain = try allocator.alloc(u8, first_len + second_len);
    defer allocator.free(plain);
    const wire = try allocator.alloc(u8, plain.len + 256);
    defer allocator.free(wire);
    var random = std.Random.DefaultPrng.init(0x7e0d958d);
    const pattern = "codec=zstd transport=source-sink state=ready\n";
    for (plain, 0..) |*byte, i| {
        byte.* = if (i % 256 < 19) random.random().int(u8) else pattern[i % pattern.len];
    }

    const reference = try Reference.init(runtime);
    var stream = try Reference.Stream.init(reference);
    defer stream.deinit();
    var source: Source = .{ .bytes = plain, .end = prefix_len };
    var output: Sink = .{ .source = &source, .bytes = wire };
    const sink = output.view();
    const opts: zstd.NativeFrameOptions = .{ .window_log = 15, .block_size_max = block_len, .content_checksum = true };
    var scratch: [997]u8 = undefined;
    var encoder: zstd.SourceEncoder = try vort.ZstdSourceEncoder.init(allocator, .{
        .encode = opts,
        .expected_input_len = first_len,
        .output_offset = output_base,
        .max_output_len = wire.len,
    }, &scratch);
    defer encoder.deinit();

    const prefix: zstd.SourceEncoder.InputRange = .{ .offset = input_base, .len = prefix_len };
    try expectError(error.SourceReadFailed, encoder.writeSource(source.view(), prefix, sink));
    try expectEqual(read_fault_at, source.pos);
    try expectEqual(@as(?usize, null), source.fail_at);

    const write_stop = output.pos + 2;
    output.fail_at = write_stop;
    try expectError(error.SinkWriteFailed, encoder.writeSource(source.view(), prefix, sink));
    const paused = encoder.snapshot();
    try expectEqual(write_stop, output.pos);
    try expectEqual(output.pos, paused.output_written);
    try expect(paused.pending_output > 0);
    try expect(source.pos < prefix_len);
    // Resume the same range, but reject any read until all pending wire is published.
    output.retry_end = output.pos + paused.pending_output;
    source.blocked = true;
    try encoder.writeSource(source.view(), prefix, sink);
    try expectEqual(@as(?usize, null), output.retry_end);
    try expectEqual(prefix_len, source.pos);

    const prefix_reads = source.calls;
    const flush_stop = output.pos + 2;
    output.fail_at = flush_stop;
    try expectError(error.SinkWriteFailed, encoder.flush(sink));
    try expectEqual(flush_stop, output.pos);
    try expect(encoder.snapshot().pending_output > 0);
    try encoder.flush(sink);
    const flush_end = output.pos;
    try expectEqual(prefix_reads, source.calls);
    try expectEqual(prefix_len, encoder.snapshot().frame_input);
    try expectDrained(&encoder, &output, prefix_len, 0, false);
    try stream.check(wire[0..flush_end], plain[0..prefix_len], .flush);

    source.end = first_len;
    try encoder.writeSource(source.view(), .{ .offset = input_base + prefix_len, .len = first_len - prefix_len }, sink);
    try expectEqual(first_len, source.pos);
    const first_reads = source.calls;
    const finish_stop = output.pos + 2;
    output.fail_at = finish_stop;
    try expectError(error.SinkWriteFailed, encoder.finish(sink));
    try expectEqual(finish_stop, output.pos);
    try expect(encoder.snapshot().pending_output > 0);
    const first = try encoder.finish(sink);
    const first_end = output.pos;
    try expectEqual(first_reads, source.calls);
    try expectEqual(zstd.SourceEncoder.Result{
        .input_read = first_len,
        .output_written = first_end,
        .next_output_offset = output_base + first_end,
        .frame_count = 1,
    }, first);
    try expectDrained(&encoder, &output, first_len, 1, true);
    try stream.check(wire[0..first_end], plain[0..first_len], .finish);

    var next_opts = opts;
    next_opts.include_content_size = false;
    try encoder.nextFrame(next_opts, null, null);
    try expectDrained(&encoder, &output, first_len, 1, false);
    try expectEqual(0, encoder.snapshot().frame_input);
    source.end = plain.len;
    try encoder.writeSource(source.view(), .{ .offset = input_base + first_len }, sink);
    try expectEqual(plain.len, source.pos);
    const second = try encoder.finish(sink);
    const second_end = output.pos;
    try expectEqual(zstd.SourceEncoder.Result{
        .input_read = plain.len,
        .output_written = second_end,
        .next_output_offset = output_base + second_end,
        .frame_count = 2,
    }, second);
    const final_calls = output.calls;
    try expectEqual(second, try encoder.finish(sink));
    try expectEqual(final_calls, output.calls);
    try expectDrained(&encoder, &output, plain.len, 2, true);
    try expect(source.short_reads > 0 and output.short_writes > 0);
    try sink.finish(second.next_output_offset);
    try expectEqual(@as(?u64, second.next_output_offset), output.committed);

    try stream.check(wire[0..second_end], plain, .finish);
    try expectEqual(first_len, reference.content_size(wire.ptr, first_end));
    try expectEqual(Reference.content_size_unknown, reference.content_size(wire[first_end..].ptr, second_end - first_end));
    try reference.verifyChecksum(wire[0..first_end], plain[0..first_len]);
    try reference.verifyChecksum(wire[first_end..second_end], plain[first_len..]);
    try writer.print("producer=vort-source-encoder frames=2 decoded={d} wire={d} flush_decoded={d} flush_wire={d} source_retries=1 sink_retries=3 checksums_rejected=2 status=ok\n", .{
        plain.len, second_end, prefix_len, flush_end,
    });
}
