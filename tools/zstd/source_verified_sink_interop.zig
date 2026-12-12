//! Cross-decode checksummed streams and verify frame publication across sink failures.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const Decoder = vort.ZstdSourceSinkDecoder;
const block_len = 128 * 1024;
const first_len = block_len + 2041;
const second_len = block_len + 7019;
const input_base: u64 = 0x1_0000_0027;
const output_base: u64 = 0x2_0000_0051;

const Producer = enum {
    libzstd,
    vort,

    fn encode(self: Producer, runtime: *Runtime, allocator: std.mem.Allocator, plain: []const u8, known_size: bool) ![]const u8 {
        const wire = switch (self) {
            .libzstd => try runtime.encodeAdvancedAlloc(allocator, plain, .{
                .content_size = known_size,
                .checksum = true,
                .window_log = 17,
            }),
            .vort => try zstd.encodeFrameWithLevelAndOptionsAlloc(allocator, plain, 3, .{
                .include_content_size = known_size,
                .content_checksum = true,
                .window_log = 17,
            }),
        };
        errdefer allocator.free(wire);
        var blocks = try zstd.NativeFrameBlockIterator.init(wire);
        try expectEqual(if (known_size) @as(?u64, plain.len) else null, blocks.header.content_size);
        try expect(blocks.header.has_checksum);
        const first = (try blocks.next()) orelse return error.MissingFirstBlock;
        const last = (try blocks.next()) orelse return error.MissingFinalBlock;
        try expect(first.block_type == .compressed and !first.last and last.last);
        try expectEqual(wire.len, blocks.next_header_offset);
        return wire;
    }
};

const Source = struct {
    wire: []const u8,
    lower: usize = 0,
    upper: usize,
    furthest: usize = 0,
    reads: usize = 0,
    rejected_reads: usize = 0,

    fn view(self: *Source) vort.ByteSource {
        return .{ .context = self, .len = input_base + self.wire.len, .read_at = readAt, .max_read_size = 89 };
    }

    fn readAt(raw: *anyopaque, absolute: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        self.reads += 1;
        const offset = absolute -| input_base;
        if (absolute < input_base or offset < self.lower or offset >= self.upper or output.len > self.upper - offset) {
            self.rejected_reads += 1;
            return error.SourceReadFailed;
        }
        const start: usize = @intCast(offset);
        const end = start + @min(53, output.len);
        self.furthest = @max(self.furthest, end);
        @memcpy(output[0 .. end - start], self.wire[start..end]);
        return end - start;
    }
};

const Sink = struct {
    source: *Source,
    output: []u8,
    written: usize = 0,
    calls: usize = 0,
    first_frame_calls: usize = 0,
    reads_at_first_write: usize = 0,
    fail_at: usize,
    failures: usize = 0,

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 251 };
    }

    fn writeAt(raw: *anyopaque, absolute: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.calls += 1;
        if (absolute != output_base + self.written) return error.SinkWriteFailed;
        if (self.written == 0) {
            // Require the checksum to have been read and forbid rereading the frame.
            if (self.source.furthest != self.source.upper) return error.SinkWriteFailed;
            self.reads_at_first_write = self.source.reads;
            self.source.lower = self.source.upper;
        }
        if (self.written == self.fail_at) {
            self.failures += 1;
            return error.SinkWriteFailed;
        }
        const amount = @min(input.len, 193, self.fail_at - self.written);
        const end = self.written + amount;
        if (end > self.output.len or (self.written < first_len and end > first_len)) return error.SinkWriteFailed;
        @memcpy(self.output[self.written..end], input[0..amount]);
        self.written = end;
        if (end == first_len) {
            // Permit source access to the second frame only after draining the first.
            self.source.upper = self.source.wire.len;
            self.first_frame_calls = self.calls;
        }
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn verifyVort(
    wire: []const u8,
    first_end: usize,
    plain: []const u8,
    workspace: zstd.SourceFrameWorkspace,
    small_scratch: []u8,
    large_scratch: []u8,
    output: []u8,
    expected_failure: ?Decoder.Error,
) !void {
    var source: Source = .{ .wire = wire, .upper = first_end };
    var sink: Sink = .{ .source = &source, .output = output, .fail_at = output.len };
    var decoder: Decoder = undefined;
    try decoder.initVerified(source.view(), workspace, small_scratch[0 .. first_len - 1], .{
        .input_offset = input_base,
        .input_len = wire.len,
        .output_offset = output_base,
    });

    try expectError(error.OutputTooSmall, decoder.pump(sink.view()));
    try expectEqual(@as(?u64, first_len), decoder.requiredFrameScratchLen());
    try expectEqual(0, sink.calls);
    try decoder.replaceFrameScratch(small_scratch);

    for ([_]usize{ first_len / 2, first_len - 19 }, 1..) |fault, i| {
        sink.fail_at = fault;
        try expectError(error.SinkWriteFailed, decoder.pump(sink.view()));
        try expectEqual(i, sink.failures);
        try expectEqual(sink.reads_at_first_write, source.reads);
        const snap = decoder.snapshot();
        try expectEqual(input_base, snap.next_input_offset);
        try expectEqual(output_base + fault, snap.next_output_offset);
        try expectEqual(0, snap.complete_output_written);
        try expectEqual(first_len - fault, snap.pending_output);
        try expectEqual(0, snap.data_frames);
        try expectEqualSlices(u8, plain[0..fault], output[0..sink.written]);
    }

    sink.fail_at = output.len;
    try expectError(error.OutputTooSmall, decoder.pump(sink.view()));
    try expectEqual(@as(?u64, second_len), decoder.requiredFrameScratchLen());
    try expectEqual(first_len, sink.written);
    try expectEqual(sink.first_frame_calls, sink.calls);
    try decoder.replaceFrameScratch(large_scratch);
    try expectEqual(@as(?u64, null), decoder.requiredFrameScratchLen());

    if (expected_failure) |err| {
        try expectError(err, decoder.pump(sink.view()));
        try expectEqual(first_len, sink.written);
        try expectEqual(sink.first_frame_calls, sink.calls);
        const snap = decoder.snapshot();
        try expectEqual(input_base + first_end, snap.next_input_offset);
        try expectEqual(output_base + first_len, snap.next_output_offset);
        try expectEqual(first_len, snap.output_written);
        try expectEqual(first_len, snap.complete_output_written);
        try expectEqual(0, snap.pending_output);
        try expectEqual(1, snap.data_frames);
        try expect(!snap.done);
    } else {
        const result = try decoder.pump(sink.view());
        try expectEqual(wire.len, result.input_read);
        try expectEqual(input_base + wire.len, result.next_input_offset);
        try expectEqual(output_base + plain.len, result.next_output_offset);
        try expectEqual(plain.len, result.output_written);
        try expectEqual(plain.len, sink.written);
        try expectEqual(2, result.data_frames);
        try expect(decoder.snapshot().done);
    }
    try expectEqual(0, source.rejected_reads);
    try expectEqualSlices(u8, plain[0..sink.written], output[0..sink.written]);
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime) !void {
    const plain = try allocator.alloc(u8, first_len + second_len);
    defer allocator.free(plain);
    var random = std.Random.DefaultPrng.init(0x29ca397668);
    const pattern = "service=vort stage=verified-sink status=ready\n";
    for (plain, 0..) |*byte, i| {
        byte.* = if (i % 256 < 16) random.random().int(u8) else pattern[i % pattern.len];
    }

    const output = try allocator.alloc(u8, plain.len);
    defer allocator.free(output);
    const small_scratch = try allocator.alloc(u8, first_len);
    defer allocator.free(small_scratch);
    const large_scratch = try allocator.alloc(u8, second_len);
    defer allocator.free(large_scratch);
    const history = try allocator.alloc(u8, block_len);
    defer allocator.free(history);
    const staging = try allocator.alloc(u8, block_len);
    defer allocator.free(staging);
    var literals: [47]u8 = undefined;
    var sequences: [71]u8 = undefined;
    const workspace: zstd.SourceFrameWorkspace = .{
        .history = history,
        .staging = staging,
        .literal_page = &literals,
        .sequence_page = &sequences,
    };

    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable;
    const checksum_wrong: c_uint = 22; // ZSTD_error_checksum_wrong in zstd_errors.h.
    for ([_]Producer{ .libzstd, .vort }) |producer| {
        errdefer std.debug.print("Verified source-to-sink differential failed for {s} wire\n", .{@tagName(producer)});
        const first = try producer.encode(runtime, allocator, plain[0..first_len], true);
        defer allocator.free(first);
        const second = try producer.encode(runtime, allocator, plain[first_len..], false);
        defer allocator.free(second);
        const wire = try std.mem.concat(allocator, u8, &.{ first, second });
        defer allocator.free(wire);

        try runtime.decode(wire, output);
        try expectEqualSlices(u8, plain, output);
        try verifyVort(wire, first.len, plain, workspace, small_scratch, large_scratch, output, null);

        // Shorten the final checksum or change it without touching the payload.
        const truncated = wire[0 .. wire.len - 1];
        const truncated_status = runtime.decompress(output.ptr, output.len, truncated.ptr, truncated.len);
        // The reference one-shot decoder reports a short checksum as checksum_wrong.
        try expectEqual(checksum_wrong, get_error_code(truncated_status));
        try verifyVort(truncated, first.len, plain, workspace, small_scratch, large_scratch, output, error.TruncatedFrame);
        wire[wire.len - 1] ^= 0x80;
        const corrupt_status = runtime.decompress(output.ptr, output.len, wire.ptr, wire.len);
        try expectEqual(checksum_wrong, get_error_code(corrupt_status));
        try verifyVort(wire, first.len, plain, workspace, small_scratch, large_scratch, output, error.ChecksumMismatch);

        try out.print("mode=verified producer={s} wire={d} decoded={d} sink_retries=2 truncated_rejected=true checksum_rejected=true status=ok\n", .{
            @tagName(producer), wire.len, plain.len,
        });
        try out.flush();
    }
}
