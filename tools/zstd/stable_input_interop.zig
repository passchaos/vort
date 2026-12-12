//! Cross-decode checksummed stable-input frames produced by Vort and libzstd.
const std = @import("std");
const zstd = @import("vort").zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;
const Parameter = @import("reference_parameters.zig").Parameter;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualDeep = std.testing.expectEqualDeep;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;

const block_len = 128 * 1024;
const plain_len = 2 * block_len - 173;
const prefixes = [_]usize{ 17, block_len / 2 + 3, block_len + 63, plain_len - 23, plain_len };
const output_limit = 251;
const window_log = 19;
const unexposed_byte = 0xa5;

const Reference = struct {
    const In = extern struct { src: [*]const u8, size: usize = 0, pos: usize = 0 };
    const Out = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
    const Directive = enum(c_int) { continue_input = 0, end_frame = 2 };
    const CompressStream2 = *const fn (*anyopaque, *Out, *In, Directive) callconv(.c) usize;
    const GetErrorCode = *const fn (usize) callconv(.c) c_uint;
    const stable_input = 1006; // ZSTD_c_experimentalParam9 in libzstd 1.6.0.
    const stability_condition = 50; // ZSTD_error_stabilityCondition_notRespected.
    const checksum_wrong = 22; // ZSTD_error_checksum_wrong.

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

    fn setParameter(self: Reference, context: *anyopaque, parameter: c_int, value: c_int) !void {
        const result = self.runtime.cctx_set_parameter(context, parameter, value);
        try expectEqual(0, self.get_error_code(result));
    }

    fn encode(self: Reference, plain: []const u8, storage: []u8, wire: []u8) ![]u8 {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        defer _ = self.runtime.free_cctx(context);
        try self.setParameter(context, @intFromEnum(Parameter.level), 3);
        try self.setParameter(context, @intFromEnum(Parameter.window_log), window_log);
        try self.setParameter(context, @intFromEnum(Parameter.content_size), 0);
        try self.setParameter(context, @intFromEnum(Parameter.checksum), 1);
        try self.setParameter(context, @intFromEnum(Parameter.workers), 0);
        try self.setParameter(context, stable_input, 1);

        var input: In = .{ .src = storage.ptr };
        var written: usize = 0;
        var backpressured = false;
        for (prefixes) |available| {
            @memcpy(storage[input.size..available], plain[input.size..available]);
            input.size = available;
            const directive: Directive = if (available == plain.len) .end_frame else .continue_input;
            while (true) {
                const room = wire[written..][0..@min(output_limit, wire.len - written)];
                var output: Out = .{ .dst = room.ptr, .size = room.len };
                const before = input.pos;
                const pending = self.compress_stream2(context, &output, &input, directive);
                try expectEqual(0, self.get_error_code(pending));
                try expect(before <= input.pos and input.pos <= available and output.pos <= room.len);
                written += output.pos;
                backpressured = backpressured or (output.pos == output_limit and pending != 0);
                if (input.pos == available and (directive == .continue_input or pending == 0)) break;
                try expect(input.pos != before or output.pos != 0);
            }
            if (available == prefixes[2]) try self.verifyStability(context, input);
        }
        try expect(backpressured);
        return wire[0..written];
    }

    fn verifyStability(self: Reference, context: *anyopaque, input: In) !void {
        var scratch: [output_limit]u8 = undefined;
        var output: Out = .{ .dst = &scratch, .size = scratch.len };
        var moved = input;
        moved.src += 1; // The shifted range fits within the backing allocation.
        try expectEqual(stability_condition, self.get_error_code(self.compress_stream2(context, &output, &moved, .continue_input)));
        var rewound = input;
        rewound.pos -= 1;
        try expectEqual(stability_condition, self.get_error_code(self.compress_stream2(context, &output, &rewound, .continue_input)));
        try expectEqual(0, output.pos);
    }
};

fn encodeVort(allocator: std.mem.Allocator, plain: []const u8, storage: []u8, wire: []u8) ![]u8 {
    var encoder = try zstd.NativeIncrementalFrameEncoder.init(allocator, .{
        .include_content_size = false,
        .content_checksum = true,
        .window_log = window_log,
        .strategy = .greedy,
    });
    defer encoder.deinit();
    try encoder.bindStableInput(storage);

    var accepted: usize = 0;
    var written: usize = 0;
    var backpressured = false;
    for (prefixes) |available| {
        @memcpy(storage[accepted..available], plain[accepted..available]);
        const directive: zstd.NativeIncrementalFrameEncoder.Directive = if (available == plain.len) .end else .@"continue";
        while (true) {
            const room = wire[written..][0..@min(output_limit, wire.len - written)];
            const result = try encoder.stepStableInput(available, room, directive);
            try expect(result.progress.input_read <= available - accepted);
            try expect(result.progress.output_written <= room.len);
            accepted += result.progress.input_read;
            written += result.progress.output_written;
            if (result.status != .need_output) {
                const expected_status: @TypeOf(result.status) = if (directive == .end) .done else .need_input;
                try expectEqual(available, accepted);
                try expectEqual(expected_status, result.status);
                break;
            }
            try expect(result.progress.input_read != 0 or result.progress.output_written != 0);
            backpressured = true;
        }
        if (available == prefixes[0]) {
            const before = encoder.snapshot();
            const room = wire[written..][0..output_limit];
            try expectError(error.InvalidBlockPlan, encoder.stepStableInput(accepted - 1, room, .@"continue"));
            try expectError(error.InvalidBlockPlan, encoder.stepStableInput(storage.len + 1, room, .@"continue"));
            try expectError(error.InvalidBlockPlan, encoder.stepStableInput(accepted, storage[available..][0..1], .@"continue"));
            try expectEqual(unexposed_byte, storage[available]);
            try expectError(error.InvalidStreamState, encoder.clearStableInput());
            try expectEqualDeep(before, encoder.snapshot());
        }
    }
    try expect(backpressured);
    try encoder.clearStableInput();
    return wire[0..written];
}

fn verifyHistory(wire: []const u8) !usize {
    var blocks = try zstd.NativeFrameBlockIterator.init(wire);
    try expect(blocks.header.has_checksum);
    try expectEqual(@as(?u64, null), blocks.header.content_size);
    const first = (try blocks.next()) orelse return error.MissingFirstBlock;
    const second = (try blocks.next()) orelse return error.MissingSecondBlock;
    try expect(first.block_type == .raw and first.payload_len == block_len and !first.last);
    // The second block is random bytes repeated from the first block. Its
    // encoded size requires a match that references the earlier block.
    try expect(second.block_type == .compressed and second.payload_len < 1024 and second.last);
    try expectEqual(wire.len, blocks.next_header_offset);
    return second.payload_len;
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime) !void {
    const reference = try Reference.init(runtime);
    const plain = try allocator.alloc(u8, plain_len);
    defer allocator.free(plain);
    var random = std.Random.DefaultPrng.init(0xfbd4_3928_a50c_167e);
    random.random().bytes(plain[0..block_len]);
    @memcpy(plain[block_len..], plain[0 .. plain_len - block_len]);

    const storage = try allocator.alloc(u8, plain.len);
    defer allocator.free(storage);
    const decoded = try allocator.alloc(u8, plain.len);
    defer allocator.free(decoded);
    const bound = runtime.compress_bound(plain.len);
    try expectEqual(0, reference.get_error_code(bound));
    const destination = try allocator.alloc(u8, bound);
    defer allocator.free(destination);

    @memset(storage, unexposed_byte);
    const reference_wire = try reference.encode(plain, storage, destination);
    const reference_match_block = try verifyHistory(reference_wire);
    try expectEqual(plain.len, try zstd.decodeFrameIntoExactSize(reference_wire, decoded, plain.len));
    try expectEqualSlices(u8, plain, decoded);
    reference_wire[reference_wire.len - 1] ^= 0x80;
    try expectError(error.ChecksumMismatch, zstd.decodeFrameIntoExactSize(reference_wire, decoded, plain.len));

    @memset(storage, unexposed_byte);
    const vort_wire = try encodeVort(allocator, plain, storage, destination);
    const vort_match_block = try verifyHistory(vort_wire);
    try runtime.decode(vort_wire, decoded);
    try expectEqualSlices(u8, plain, decoded);
    vort_wire[vort_wire.len - 1] ^= 0x80;
    const checksum_status = runtime.decompress(decoded.ptr, decoded.len, vort_wire.ptr, vort_wire.len);
    try expectEqual(Reference.checksum_wrong, reference.get_error_code(checksum_status));

    try out.print("stable_input=true prefixes={d} output_limit={d} decoded={d} reference_wire={d} vort_wire={d} reference_history_block={d} vort_history_block={d} checksum_rejections=2 status=ok\n", .{
        prefixes.len, output_limit, plain.len, reference_wire.len, vort_wire.len, reference_match_block, vort_match_block,
    });
}
