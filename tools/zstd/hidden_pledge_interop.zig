//! Compare pledged source lengths with the content size field disabled.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libzstd_runtime.zig").Runtime;
const Parameter = @import("reference_parameters.zig").Parameter;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualDeep = std.testing.expectEqualDeep;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;

const plain = "zstd hidden pledge source input\n" ** 97;
const prefix_len = plain.len / 3;

const Reference = struct {
    const In = extern struct { src: [*]const u8, size: usize, pos: usize = 0 };
    const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
    const Directive = enum(c_int) { continue_input = 0, end_frame = 2 };
    const CompressStream2 = *const fn (*anyopaque, *Out, *In, Directive) callconv(.c) usize;
    const SetPledgedSize = *const fn (*anyopaque, c_ulonglong) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const GetFrameContentSize = *const fn ([*]const u8, usize) callconv(.c) c_ulonglong;
    const checksum_wrong = 22; // ZSTD_error_checksum_wrong.
    const source_size_wrong = 72; // ZSTD_error_srcSize_wrong.
    const content_size_unknown = std.math.maxInt(c_ulonglong); // ZSTD_CONTENTSIZE_UNKNOWN.

    runtime: *Runtime,
    compress_stream2: CompressStream2,
    set_pledged_size: SetPledgedSize,
    get_error_code: GetErrorCode,
    get_frame_content_size: GetFrameContentSize,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .compress_stream2 = runtime.library.lookup(CompressStream2, "ZSTD_compressStream2") orelse return error.ReferenceUnavailable,
            .set_pledged_size = runtime.library.lookup(SetPledgedSize, "ZSTD_CCtx_setPledgedSrcSize") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
            .get_frame_content_size = runtime.library.lookup(GetFrameContentSize, "ZSTD_getFrameContentSize") orelse return error.ReferenceUnavailable,
        };
    }

    fn encode(self: Reference, pledged_len: c_ulonglong, destination: []u8) ![]u8 {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        defer _ = self.runtime.free_cctx(context);
        try expectEqual(0, self.runtime.cctx_set_parameter(context, @intFromEnum(Parameter.content_size), 0));
        try expectEqual(1, self.runtime.cctx_set_parameter(context, @intFromEnum(Parameter.checksum), 1));
        try expectEqual(0, self.set_pledged_size(context, pledged_len));

        // An initial ZSTD_e_end would replace the pledge with the supplied length.
        var input: In = .{ .src = plain.ptr, .size = prefix_len };
        var output: Out = .{ .dst = destination.ptr, .size = destination.len };
        const continued = self.compress_stream2(context, &output, &input, .continue_input);
        try expectEqual(0, self.get_error_code(continued));
        try expectEqual(prefix_len, input.pos);

        input.size = plain.len;
        const finished = self.compress_stream2(context, &output, &input, .end_frame);
        if (self.get_error_code(finished) == source_size_wrong) return error.SizeMismatch;
        // The entire fixture and stream trailer fit in destination.
        try expectEqual(0, finished);
        try expectEqual(plain.len, input.pos);
        return destination[0..output.pos];
    }

    fn verifyFrame(self: Reference, wire: []u8) !void {
        try expectEqual(content_size_unknown, self.get_frame_content_size(wire.ptr, wire.len));
        var decoded: [plain.len]u8 = undefined;
        try self.runtime.decode(wire, &decoded);
        try expectEqualSlices(u8, plain, &decoded);

        wire[wire.len - 1] ^= 0x80;
        defer wire[wire.len - 1] ^= 0x80;
        const status = self.runtime.decompress(&decoded, decoded.len, wire.ptr, wire.len);
        try expectEqual(checksum_wrong, self.get_error_code(status));
    }
};

fn rejectRead(_: *anyopaque, _: u64, _: []u8) error{SourceReadFailed}!usize {
    return error.SourceReadFailed;
}

fn rejectWrite(_: *anyopaque, _: u64, _: []const u8) error{SinkWriteFailed}!usize {
    return error.SinkWriteFailed;
}

fn verifyVort(allocator: std.mem.Allocator, reference: Reference) !usize {
    var input: vort.SliceByteSource = .{ .bytes = plain ++ "!" };
    const source = input.source();
    var output = vort.BufferByteSink.init(allocator);
    defer output.deinit();
    const sink = output.sink();
    var scratch: [211]u8 = undefined;
    var encoder = try vort.ZstdSourceEncoder.init(allocator, .{
        .encode = .{
            .include_content_size = false,
            .content_checksum = true,
            .block_size_max = 1024,
        },
        .expected_input_len = plain.len,
    }, &scratch);
    defer encoder.deinit();

    try encoder.writeSource(source, .{ .len = prefix_len }, sink);
    const prefix = encoder.snapshot();
    try expectEqual(prefix_len, prefix.frame_input);
    try expect(prefix.output_written > 0);

    var forbidden_sink = sink;
    forbidden_sink.write_at = rejectWrite;
    try expectError(error.SizeMismatch, encoder.finish(forbidden_sink));
    try expectEqualDeep(prefix, encoder.snapshot());

    var forbidden_source = source;
    forbidden_source.read_at = rejectRead;
    // This range includes one valid source byte beyond the frame pledge.
    try expectError(error.SizeMismatch, encoder.writeSource(forbidden_source, .{ .offset = prefix_len }, forbidden_sink));
    try expectEqualDeep(prefix, encoder.snapshot());

    try encoder.writeSource(source, .{ .offset = prefix_len, .len = plain.len - prefix_len }, sink);
    const result = try encoder.finish(sink);
    try expectEqual(plain.len, result.input_read);
    try expectEqual(1, result.frame_count);
    try expectEqual(output.bytes.items.len, result.output_written);
    try reference.verifyFrame(output.bytes.items);
    return output.bytes.items.len;
}

pub fn verify(allocator: std.mem.Allocator, writer: *std.Io.Writer, runtime: *Runtime) !void {
    const reference = try Reference.init(runtime);
    var destination: [plain.len + 128]u8 = undefined;
    try expectError(error.SizeMismatch, reference.encode(plain.len + 1, &destination));
    try expectError(error.SizeMismatch, reference.encode(plain.len - 1, &destination));

    const wire = try reference.encode(plain.len, &destination);
    try reference.verifyFrame(wire);
    const decoded = try vort.zstd.decodeFrameAllocExactSize(allocator, wire, plain.len);
    defer allocator.free(decoded);
    try expectEqualSlices(u8, plain, decoded);

    const vort_wire_len = try verifyVort(allocator, reference);
    try writer.print("hidden_pledge=true decoded={d} reference_wire={d} vort_wire={d} reference_size_errors=2 vort_preflight_errors=2 checksum_rejections=2 status=ok\n", .{
        plain.len, wire.len, vort_wire_len,
    });
}
