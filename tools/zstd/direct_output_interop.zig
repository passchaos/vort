//! Cross-decode checksummed frames written directly to caller-owned output.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;
const Parameter = @import("reference_parameters.zig").Parameter;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const Encoder = zstd.NativeIncrementalFrameEncoder;
const block_len = 128 * 1024;
const plain_len = 2 * block_len - 173;
const window_log = 19;
const options: zstd.NativeFrameOptions = .{
    .include_content_size = false,
    .content_checksum = true,
    .window_log = window_log,
    .strategy = .greedy,
};

const Reference = struct {
    const In = extern struct { src: [*]const u8, size: usize, pos: usize = 0 };
    const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
    const Directive = enum(c_int) { flush = 1, end = 2 };
    const CompressStream2 = *const fn (*anyopaque, *Out, *In, Directive) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const stable_output = 1007; // ZSTD_c_experimentalParam10 in libzstd 1.6.0.
    const stability_condition = 50; // ZSTD_error_stabilityCondition_notRespected.
    const destination_too_small = 70; // ZSTD_error_dstSize_tooSmall.

    runtime: *Runtime,
    compress_stream2: CompressStream2,
    get_error_code: GetErrorCode,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .compress_stream2 = runtime.library.lookup(CompressStream2, "ZSTD_compressStream2") orelse return error.ReferenceUnavailable,
            .get_error_code = runtime.library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
        };
    }

    fn createContext(self: Reference) !*anyopaque {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        errdefer _ = self.runtime.free_cctx(context);
        for ([_]struct { parameter: c_int, value: c_int }{
            .{ .parameter = @intFromEnum(Parameter.level), .value = 3 },
            .{ .parameter = @intFromEnum(Parameter.window_log), .value = window_log },
            .{ .parameter = @intFromEnum(Parameter.content_size), .value = 0 },
            .{ .parameter = @intFromEnum(Parameter.checksum), .value = 1 },
            .{ .parameter = @intFromEnum(Parameter.workers), .value = 0 },
            .{ .parameter = stable_output, .value = 1 },
        }) |setting| {
            const status = self.runtime.cctx_set_parameter(context, setting.parameter, setting.value);
            try expectEqual(0, self.get_error_code(status));
        }
        return context;
    }

    fn verifyInsufficientOutput(self: Reference, plain: []const u8) !void {
        const context = try self.createContext();
        defer _ = self.runtime.free_cctx(context);
        var scratch: [1]u8 = undefined;
        var input: In = .{ .src = plain.ptr, .size = plain.len };
        var output: Out = .{ .dst = &scratch, .size = scratch.len };
        const status = self.compress_stream2(context, &output, &input, .flush);
        try expectEqual(destination_too_small, self.get_error_code(status));
        try expectEqual(0, output.pos);
    }

    fn encode(self: Reference, plain: []const u8, storage: []u8) ![]const u8 {
        // Leave one byte in the allocation for the rejected growth attempt.
        const wire = storage[0 .. storage.len - 1];
        const context = try self.createContext();
        defer _ = self.runtime.free_cctx(context);

        var input: In = .{ .src = plain.ptr, .size = block_len };
        var output: Out = .{ .dst = wire.ptr, .size = wire.len };
        try expectEqual(0, self.compress_stream2(context, &output, &input, .flush));
        try expectEqual(block_len, input.pos);
        try expect(output.pos != 0 and output.pos < wire.len - 1);
        const first_end = output.pos;
        const rest = wire[first_end..];
        input = .{ .src = plain[block_len..].ptr, .size = plain.len - block_len };

        for ([_]usize{ rest.len + 1, rest.len - 1 }) |size| {
            output = .{ .dst = rest.ptr, .size = size };
            const status = self.compress_stream2(context, &output, &input, .end);
            try expectEqual(stability_condition, self.get_error_code(status));
            try expectEqual(0, input.pos);
            try expectEqual(0, output.pos);
        }

        // A rebased destination is accepted when the remaining capacity matches.
        output = .{ .dst = rest.ptr, .size = rest.len };
        try expectEqual(0, self.compress_stream2(context, &output, &input, .end));
        try expectEqual(input.size, input.pos);
        try expect(output.pos != 0 and output.pos <= rest.len);
        const encoded = wire[0 .. first_end + output.pos];
        try verifyWire(encoded, first_end);
        return encoded;
    }
};

fn verifyWire(wire: []const u8, first_end: usize) !void {
    var blocks = try zstd.NativeFrameBlockIterator.init(wire);
    try expect(blocks.header.has_checksum);
    try expectEqual(@as(?u64, null), blocks.header.content_size);
    const first = (try blocks.next()) orelse return error.MissingFirstBlock;
    const last = (try blocks.next()) orelse return error.MissingFinalBlock;
    try expect(first.block_type == .raw and first.payload_len == block_len and !first.last);
    try expectEqual(first_end, first.next_header_offset);
    // The fixture's tail repeats random bytes from the first block.
    try expect(last.block_type == .compressed and last.payload_len < 1024 and last.last);
    try expectEqual(wire.len, blocks.next_header_offset);
}

fn encodeCopied(allocator: std.mem.Allocator, plain: []const u8, wire: []u8) !struct { len: usize, first_end: usize } {
    var encoder = try Encoder.init(allocator, options);
    defer encoder.deinit();

    const first = try encoder.stepWithDirective(plain[0..block_len], wire, .flush);
    try expectEqual(.need_input, first.status);
    try expectEqual(block_len, first.progress.input_read);
    const first_end = first.progress.output_written;
    const last = try encoder.stepWithDirective(plain[block_len..], wire[first_end..], .end);
    try expectEqual(.done, last.status);
    try expectEqual(plain.len - block_len, last.progress.input_read);
    const len = first_end + last.progress.output_written;
    try verifyWire(wire[0..len], first_end);
    return .{ .len = len, .first_end = first_end };
}

fn expectCapacityRefusal(encoder: *const Encoder, outcome: Encoder.StepOutcome, expected: vort.Progress) !void {
    switch (outcome) {
        .failure => |failure| {
            try expectEqual(error.OutputTooSmall, failure.err);
            try expectEqual(expected, failure.progress);
        },
        .result => return error.ExpectedDirectCapacityRefusal,
    }
    try expectEqual(0, encoder.pendingOutputLen());
}

fn verifyVort(allocator: std.mem.Allocator, plain: []const u8, expected: []const u8, first_end: usize, wire: []u8) !void {
    var encoder = try Encoder.init(allocator, options);
    defer encoder.deinit();
    const header_len = (try zstd.inspectNativeFrameHeader(expected)).payload_offset;

    const first_short = encoder.stepDirectDetailed(plain[0..block_len], wire[0 .. first_end - 1], .flush);
    try expectCapacityRefusal(&encoder, first_short, .{ .input_read = block_len, .output_written = header_len });
    try expectEqualSlices(u8, expected[0..header_len], wire[0..header_len]);
    const first = try encoder.stepDirect(&.{}, wire[header_len..first_end], .flush);
    try expectEqual(.need_input, first.status);
    try expectEqual(vort.Progress{ .output_written = first_end - header_len }, first.progress);
    try expectEqual(0, encoder.pendingOutputLen());

    const last_short = encoder.stepDirectDetailed(plain[block_len..], wire[first_end .. wire.len - 1], .end);
    try expectCapacityRefusal(&encoder, last_short, .{ .input_read = plain.len - block_len });
    const last = try encoder.stepDirect(&.{}, wire[first_end..], .end);
    try expectEqual(.done, last.status);
    try expectEqual(vort.Progress{ .output_written = wire.len - first_end }, last.progress);
    try expectEqual(0, encoder.pendingOutputLen());
    try expectEqualSlices(u8, expected, wire);
}

fn verifyVortStableInput(allocator: std.mem.Allocator, plain: []const u8, expected: []const u8, first_end: usize, wire: []u8) !void {
    var encoder = try Encoder.init(allocator, options);
    defer encoder.deinit();
    try encoder.bindStableInput(plain);
    const first = try encoder.stepStableInputDirect(block_len, wire[0..first_end], .flush);
    try expectEqual(.need_input, first.status);
    try expectEqual(vort.Progress{ .input_read = block_len, .output_written = first_end }, first.progress);
    const last = try encoder.stepStableInputDirect(plain.len, wire[first_end..], .end);
    try expectEqual(.done, last.status);
    try expectEqual(vort.Progress{ .input_read = plain.len - block_len, .output_written = wire.len - first_end }, last.progress);
    try expectEqual(0, encoder.pendingOutputLen());
    try expectEqualSlices(u8, expected, wire);
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime) !void {
    const reference = try Reference.init(runtime);
    const plain = try allocator.alloc(u8, plain_len);
    defer allocator.free(plain);
    var random = std.Random.DefaultPrng.init(0xfbd4_3928_a50c_167e);
    random.random().bytes(plain[0..block_len]);
    @memcpy(plain[block_len..], plain[0 .. plain.len - block_len]);

    const decoded = try allocator.alloc(u8, plain.len);
    defer allocator.free(decoded);
    const bound = runtime.compress_bound(plain.len);
    try expectEqual(0, runtime.is_error(bound));
    const storage = try allocator.alloc(u8, bound + 1);
    defer allocator.free(storage);
    try reference.verifyInsufficientOutput(plain[0..block_len]);
    const reference_wire = try reference.encode(plain, storage);
    try expectEqual(plain.len, try zstd.decodeFrameIntoExactSize(reference_wire, decoded, plain.len));
    try expectEqualSlices(u8, plain, decoded);

    const copied_storage = try allocator.alloc(u8, try zstd.encodedNativeFrameBoundWithOptions(plain.len, options));
    defer allocator.free(copied_storage);
    const copied = try encodeCopied(allocator, plain, copied_storage);
    const expected = copied_storage[0..copied.len];
    const wire = storage[0..copied.len];
    try verifyVort(allocator, plain, expected, copied.first_end, wire);
    try runtime.decode(wire, decoded);
    try expectEqualSlices(u8, plain, decoded);
    try verifyVortStableInput(allocator, plain, expected, copied.first_end, wire);

    try out.print("direct_output=true decoded={d} reference_wire={d} vort_wire={d} reference_geometry_rejections=2 reference_capacity_rejections=1 vort_capacity_retries=2 stable_input=true status=ok\n", .{
        plain.len, reference_wire.len, wire.len,
    });
}
