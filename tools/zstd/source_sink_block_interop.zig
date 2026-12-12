//! Compare source-to-sink block progress with libzstd's bufferless decoder.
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
const input_base: u64 = 0x1_0000_0081;
const output_base: u64 = 0x2_0000_0073;
const head_plain = "checksummed prefix\n";
const skip_payload = "meta";
const skip = "\x58\x2a\x4d\x18\x04\x00\x00\x00" ++ skip_payload;

const Reference = struct {
    // ZSTD_nextInputType_e in zstd.h.
    const Input = enum(c_uint) { frame_header, block_header, block, last_block, checksum, skippable };
    const Begin = *const fn (*anyopaque) callconv(.c) usize;
    const NextSize = *const fn (*anyopaque) callconv(.c) usize;
    const NextType = *const fn (*anyopaque) callconv(.c) Input;
    const Continue = *const fn (*anyopaque, [*]u8, usize, [*]const u8, usize) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const GetFrameHeader = *const fn (*FrameHeader, [*]const u8, usize) callconv(.c) usize;
    const checksum_wrong = 22; // ZSTD_error_checksum_wrong in zstd_errors.h.

    const FrameHeader = extern struct {
        content_size: c_ulonglong,
        window_size: c_ulonglong,
        block_size_max: c_uint,
        frame_type: enum(c_uint) { data, skippable },
        header_size: c_uint,
        dictionary_id: c_uint,
        checksum_flag: c_uint,
        reserved_1: c_uint,
        reserved_2: c_uint,
    };

    runtime: *Runtime,
    begin: Begin,
    next_size: NextSize,
    next_type: NextType,
    decompress: Continue,
    get_error_code: GetErrorCode,
    get_frame_header: GetFrameHeader,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .begin = runtime.library.lookup(Begin, "ZSTD_decompressBegin") orelse return error.ReferenceUnavailable,
            .next_size = runtime.library.lookup(NextSize, "ZSTD_nextSrcSizeToDecompress") orelse return error.ReferenceUnavailable,
            .next_type = runtime.library.lookup(NextType, "ZSTD_nextInputType") orelse return error.ReferenceUnavailable,
            .decompress = runtime.library.lookup(Continue, "ZSTD_decompressContinue") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
            .get_frame_header = runtime.library.lookup(GetFrameHeader, "ZSTD_getFrameHeader") orelse return error.ReferenceUnavailable,
        };
    }

    const Cursor = struct {
        api: Reference,
        context: *anyopaque,
        wire: []const u8,
        output: []u8,
        input_read: usize = 0,
        output_written: usize = 0,

        fn begin(self: *Cursor) !void {
            if (self.api.runtime.is_error(self.api.begin(self.context)) != 0) return error.ReferenceDecodeFailed;
        }

        fn nextSize(self: *const Cursor) usize {
            return self.api.next_size(self.context);
        }

        fn nextType(self: *const Cursor) Input {
            return self.api.next_type(self.context);
        }

        fn step(self: *Cursor) !Input {
            const amount = self.nextSize();
            if (amount == 0 or amount > self.wire.len - self.input_read) return error.UnexpectedReferenceInput;
            const kind = self.nextType();
            // Keep the entire output buffer contiguous so libzstd can borrow
            // bytes from earlier blocks as match history.
            const remaining = self.output[self.output_written..];
            const result = self.api.decompress(self.context, remaining.ptr, remaining.len, self.wire[self.input_read..].ptr, amount);
            if (self.api.runtime.is_error(result) != 0) {
                return if (self.api.get_error_code(result) == checksum_wrong)
                    error.ChecksumMismatch
                else
                    error.ReferenceDecodeFailed;
            }
            if (result > remaining.len) return error.ReferenceDecodeFailed;
            self.input_read += amount;
            self.output_written += result;
            return kind;
        }
    };
};

const Source = struct {
    wire: []const u8,
    readable_start: usize = 0,
    readable: usize = 0,

    fn view(self: *Source) vort.ByteSource {
        return .{ .context = self, .len = input_base + self.wire.len, .read_at = readAt, .max_read_size = 211 };
    }

    fn readAt(raw: *anyopaque, absolute: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        const relative = std.math.sub(u64, absolute, input_base) catch return error.SourceReadFailed;
        if (relative < self.readable_start or relative >= self.readable or output.len > self.readable - relative)
            return error.SourceReadFailed;
        const offset: usize = @intCast(relative);
        const amount = @min(output.len, 113);
        @memcpy(output[0..amount], self.wire[offset..][0..amount]);
        return amount;
    }
};

const Sink = struct {
    output: []u8,
    written: usize = 0,

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 4093 };
    }

    fn writeAt(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        if (offset != output_base + self.written) return error.SinkWriteFailed;
        const amount = @min(input.len, 1021);
        if (amount > self.output.len - self.written) return error.SinkWriteFailed;
        @memcpy(self.output[self.written..][0..amount], input[0..amount]);
        self.written += amount;
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

const Comparison = struct {
    reference: Reference.Cursor,
    source: Source,
    sink: Sink,
    decoder: Decoder = undefined,

    fn compareOutput(self: *const Comparison) !void {
        try expectEqual(self.reference.output_written, self.sink.written);
        try expectEqualSlices(u8, self.reference.output[0..self.reference.output_written], self.sink.output[0..self.sink.written]);
    }

    fn expectHeader(self: *Comparison, prior: Decoder.Checkpoint) !void {
        const start = self.reference.input_read;
        const bytes = self.reference.wire[start..];
        var header: Reference.FrameHeader = undefined;
        if (self.reference.api.get_frame_header(&header, bytes.ptr, bytes.len) != 0) return error.ReferenceDecodeFailed;
        self.source.readable = start + header.header_size;
        const offset = input_base + start;
        const end = offset + header.header_size;
        const expected: Decoder.ElementHeader = switch (header.frame_type) {
            .data => .{ .data = .{
                .input_offset = offset,
                .header_end_offset = end,
                .format = .standard,
                .content_size = if (header.content_size == std.math.maxInt(u64)) null else header.content_size,
                .window_size = header.window_size,
                .dictionary_id = header.dictionary_id,
                .has_checksum = header.checksum_flag != 0,
                .block_size_max = header.block_size_max,
            } },
            .skippable => .{ .skippable = .{
                .input_offset = offset,
                .header_end_offset = end,
                .payload_len = @intCast(header.content_size),
                .id = @intCast(header.dictionary_id),
            } },
        };
        try expectEqual(@as(?Decoder.ElementHeader, expected), try self.decoder.peekNextElementHeader());
        // Close off the header for both a repeated peek and the following pump.
        self.source.readable_start = self.source.readable;
        try expectEqual(@as(?Decoder.ElementHeader, expected), try self.decoder.peekNextElementHeader());
        try expectEqual(prior, self.decoder.checkpoint());
        try self.compareOutput();
    }

    fn expectElement(self: *Comparison, prior: Decoder.Checkpoint, skippable_bytes: ?usize) !void {
        const report = (try self.decoder.pumpNextBlock(self.sink.view())) orelse return error.MissingElement;
        const result = switch (report) {
            .element => |element| element,
            .block => return error.ExpectedElement,
        };
        var expected = prior;
        expected.compressed_offset = input_base + self.reference.input_read;
        expected.decoded_len = self.reference.output_written;
        expected.data_frames += @intFromBool(skippable_bytes == null);
        expected.skippable_frames += @intFromBool(skippable_bytes != null);
        expected.skippable_bytes += skippable_bytes orelse 0;
        try expectEqual(Decoder.Result{
            .input_read = self.reference.input_read,
            .output_written = expected.decoded_len,
            .next_input_offset = expected.compressed_offset,
            .next_output_offset = output_base + expected.decoded_len,
            .data_frames = expected.data_frames,
            .skippable_frames = expected.skippable_frames,
            .skippable_bytes = expected.skippable_bytes,
        }, result);
        try expectEqual(expected, self.decoder.checkpoint());
        try self.compareOutput();
    }

    fn verifyFrame(self: *Comparison, expected_blocks: u64, corrupt_footer: bool) !void {
        const prior = self.decoder.checkpoint();
        try self.expectHeader(prior);
        const frame_input_offset = input_base + self.reference.input_read;
        const frame_output_start = self.reference.output_written;
        try self.reference.begin();
        var block_count: u64 = 0;
        var last_block = false;
        while (self.reference.nextType() != .checksum) {
            const output_start = self.reference.output_written;
            const input_kind = try self.reference.step();
            switch (input_kind) {
                .frame_header, .block_header => try expectEqual(output_start, self.reference.output_written),
                .block, .last_block => {
                    block_count += 1;
                    last_block = input_kind == .last_block;
                    // Bound reads at libzstd's block end, including for the
                    // last block before its checksum can be read.
                    self.source.readable = self.reference.input_read;
                    const report = (try self.decoder.pumpNextBlock(self.sink.view())) orelse return error.MissingBlock;
                    const block = switch (report) {
                        .block => |block| block,
                        .element => return error.ExpectedBlock,
                    };
                    try expectEqual(frame_input_offset, block.frame_input_offset);
                    try expectEqual(input_base + self.reference.input_read, block.next_input_offset);
                    try expectEqual(self.reference.output_written - frame_output_start, block.frame_output_written);
                    try expectEqual(output_base + self.reference.output_written, block.next_output_offset);
                    try expectEqual(self.reference.output_written - output_start, block.block_output_written);
                    try expectEqual(block_count, block.block_count);
                    try expectEqual(@as(?bool, last_block), block.last_block);
                    try expectEqual(prior, self.decoder.checkpoint());
                    try self.compareOutput();
                },
                else => return error.UnexpectedReferenceInput,
            }
        }
        try expectEqual(expected_blocks, block_count);
        try expect(last_block);
        try expectEqual(4, self.reference.nextSize());
        self.source.readable = self.reference.input_read + self.reference.nextSize();
        if (corrupt_footer) {
            try expectError(error.ChecksumMismatch, self.reference.step());
            try expectError(error.ChecksumMismatch, self.decoder.pumpNextBlock(self.sink.view()));
            try expectEqual(prior, self.decoder.checkpoint());
            try self.compareOutput();
        } else {
            try expectEqual(Reference.Input.checksum, try self.reference.step());
            try expectEqual(0, self.reference.nextSize());
            try self.expectElement(prior, null);
        }
    }

    fn verifySkippable(self: *Comparison) !void {
        const prior = self.decoder.checkpoint();
        try self.expectHeader(prior);
        const input_start = self.reference.input_read;
        const output_start = self.reference.output_written;
        try self.reference.begin();
        try expectEqual(Reference.Input.frame_header, try self.reference.step());
        try expectEqual(Reference.Input.skippable, try self.reference.step());
        try expectEqual(skip_payload.len, self.reference.nextSize());
        try expectEqual(Reference.Input.skippable, try self.reference.step());
        try expectEqual(0, self.reference.nextSize());
        try expectEqual(skip.len, self.reference.input_read - input_start);
        try expectEqual(output_start, self.reference.output_written);
        self.source.readable = self.reference.input_read - skip_payload.len;
        try self.expectElement(prior, skip_payload.len);
    }
};

fn verifyWire(reference: Reference, wire: []const u8, workspace: zstd.SourceFrameWorkspace, decoded: []u8, output: []u8, corrupt_footer: bool) !void {
    const context = reference.runtime.create_dctx() orelse return error.ReferenceUnavailable;
    defer _ = reference.runtime.free_dctx(context);
    var comparison: Comparison = .{
        .reference = .{ .api = reference, .context = context, .wire = wire, .output = decoded },
        .source = .{ .wire = wire },
        .sink = .{ .output = output },
    };
    try comparison.decoder.init(comparison.source.view(), workspace, .{
        .input_offset = input_base,
        .input_len = wire.len,
        .output_offset = output_base,
    });
    try expectEqual(Decoder.Checkpoint{ .compressed_offset = input_base }, comparison.decoder.checkpoint());
    try comparison.verifyFrame(1, false);
    try comparison.verifySkippable();
    try comparison.verifyFrame(3, corrupt_footer);
    try expectEqual(output.len, comparison.sink.written);
    try expectEqual(wire.len, comparison.source.readable);
    if (!corrupt_footer) {
        try expect((try comparison.decoder.pumpNextBlock(comparison.sink.view())) == null);
        try expect(comparison.decoder.snapshot().done);
    }
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime) !void {
    const reference = try Reference.init(runtime);
    const head = try runtime.encodeAdvancedAlloc(allocator, head_plain, .{ .checksum = true });
    defer allocator.free(head);
    const plain = try allocator.alloc(u8, 2 * block_len + 3583);
    defer allocator.free(plain);
    var random = std.Random.DefaultPrng.init(0xb18a95c7d4);
    const pattern = "service=vort stage=source-sink-block status=ready\n";
    for (plain, 0..) |*byte, i| {
        byte.* = if (i % 256 < 16) random.random().int(u8) else pattern[i % pattern.len];
    }
    const decoded = try allocator.alloc(u8, head_plain.len + plain.len);
    defer allocator.free(decoded);
    const output = try allocator.alloc(u8, decoded.len);
    defer allocator.free(output);
    const history = try allocator.alloc(u8, block_len);
    defer allocator.free(history);
    const staging = try allocator.alloc(u8, block_len);
    defer allocator.free(staging);
    var literal_page: [17]u8 = undefined;
    var sequence_page: [31]u8 = undefined;
    const workspace: zstd.SourceFrameWorkspace = .{
        .history = history,
        .staging = staging,
        .literal_page = &literal_page,
        .sequence_page = &sequence_page,
    };

    for ([_]enum { libzstd, vort }{ .libzstd, .vort }) |producer| {
        errdefer std.debug.print("Source-to-sink block differential failed for {s} wire\n", .{@tagName(producer)});
        const frame = switch (producer) {
            .libzstd => try runtime.encodeAdvancedAlloc(allocator, plain, .{
                .content_size = false,
                .checksum = true,
                .window_log = 17,
            }),
            .vort => try zstd.encodeFrameWithLevelAndOptionsAlloc(allocator, plain, 3, .{
                .include_content_size = false,
                .content_checksum = true,
                .window_log = 17,
            }),
        };
        defer allocator.free(frame);
        const wire = try std.mem.concat(allocator, u8, &.{ head, skip, frame });
        defer allocator.free(wire);
        try verifyWire(reference, wire, workspace, decoded, output, false);
        try expectEqualSlices(u8, head_plain, output[0..head_plain.len]);
        try expectEqualSlices(u8, plain, output[head_plain.len..]);
        wire[wire.len - 1] ^= 0x80;
        try verifyWire(reference, wire, workspace, decoded, output, true);
        try out.print("block_oracle=bufferless producer={s} blocks=4 elements=3 headers=6 checksum_rejected=true status=ok\n", .{@tagName(producer)});
    }
}
