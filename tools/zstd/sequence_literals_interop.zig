//! Cross-decode literal-only external sequence frames with libzstd 1.6.0.
const std = @import("std");
const zstd = @import("vort").zstd;
const libzstd = @import("libzstd_runtime.zig");

const reference_version = "1.6.0";
const block_size = 1024;
const window_log = 11;

const first_match_literals = "abc";
const first_tail = "TAIL";
const first_plain = first_match_literals ** 340 ++ first_tail;
const second_cross_block_literals = "++";
const second_overlap_literals = "xyz";
const second_tail = "END!";
const cross_block_match_len = 508;
const second_plain = second_cross_block_literals ++ first_plain[0..cross_block_match_len] ++ second_overlap_literals ** 170 ++ second_tail;
const mixed_plain = first_plain ++ second_plain;
const first_literals = first_match_literals ++ first_tail;
const second_literals = second_cross_block_literals ++ second_overlap_literals ++ second_tail;
const mixed_literals = first_literals ++ second_literals;
const mixed_sequences = [_]zstd.ExternalSequence{
    .{ .literal_len = first_match_literals.len, .match_len = first_plain.len - first_literals.len, .offset = first_match_literals.len },
    .{ .literal_len = first_tail.len },
    .{ .literal_len = second_cross_block_literals.len, .match_len = cross_block_match_len, .offset = first_plain.len + second_cross_block_literals.len },
    .{ .literal_len = second_overlap_literals.len, .match_len = second_plain.len - second_literals.len - cross_block_match_len, .offset = second_overlap_literals.len },
    .{ .literal_len = second_tail.len },
};
const mixed_blocks = [_]zstd.NativeBlockType{ .compressed, .compressed };

const Reference = struct {
    const CompressFn = *const fn (?*anyopaque, [*]u8, usize, [*]const libzstd.Sequence, usize, [*]const u8, usize, usize, usize) callconv(.c) usize;
    const GetErrorNameFn = *const fn (usize) callconv(.c) [*:0]const u8;

    // Experimental parameter numbers are specific to libzstd 1.6.0.
    const Parameter = enum(c_int) {
        window_log = 101,
        min_match = 105,
        content_size = 200,
        checksum = 201,
        block_delimiters = 1008,
        validate_sequences = 1009,
        max_block_size = 1015,
    };

    runtime: *const libzstd.Runtime,
    compress: CompressFn,
    get_error_name: GetErrorNameFn,

    fn init(runtime: *libzstd.Runtime) !Reference {
        return .{
            .runtime = runtime,
            .compress = runtime.library.lookup(CompressFn, "ZSTD_compressSequencesAndLiterals") orelse return error.ReferenceUnavailable,
            .get_error_name = runtime.library.lookup(GetErrorNameFn, "ZSTD_getErrorName") orelse return error.ReferenceUnavailable,
        };
    }

    fn encodeMixedAlloc(self: Reference, allocator: std.mem.Allocator) ![]u8 {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        defer _ = self.runtime.free_cctx(context);
        try self.setParameter(context, .window_log, window_log);
        try self.setParameter(context, .min_match, 3);
        try self.setParameter(context, .content_size, 1);
        try self.setParameter(context, .checksum, 0);
        try self.setParameter(context, .block_delimiters, 1);
        try self.setParameter(context, .validate_sequences, 0);
        try self.setParameter(context, .max_block_size, block_size);

        var sequences: [mixed_sequences.len]libzstd.Sequence = undefined;
        for (&sequences, mixed_sequences) |*output, input| output.* = .{
            .offset = @intCast(input.offset),
            .literal_length = @intCast(input.literal_len),
            .match_length = @intCast(input.match_len),
        };
        // libzstd requires eight addressable bytes after the exact literal data.
        const padded_input = mixed_literals ++ "\xa5" ** 8;
        var padded: [padded_input.len]u8 = undefined;
        @memcpy(&padded, padded_input);

        const bound = try self.checked(self.runtime.compress_bound(mixed_plain.len), "ZSTD_compressBound");
        const wire = try allocator.alloc(u8, bound);
        errdefer allocator.free(wire);
        const written = try self.checked(
            self.compress(context, wire.ptr, wire.len, &sequences, sequences.len, &padded, mixed_literals.len, padded.len, mixed_plain.len),
            "ZSTD_compressSequencesAndLiterals",
        );
        try std.testing.expectEqualSlices(u8, padded_input, &padded);
        return allocator.realloc(wire, written);
    }

    fn setParameter(self: Reference, context: *anyopaque, parameter: Parameter, value: c_int) !void {
        _ = try self.checked(self.runtime.cctx_set_parameter(context, @intFromEnum(parameter), value), @tagName(parameter));
    }

    fn checked(self: Reference, status: usize, operation: []const u8) !usize {
        if (self.runtime.is_error(status) != 0) {
            std.debug.print("libzstd {s} failed with {s}\n", .{ operation, std.mem.span(self.get_error_name(status)) });
            return error.ReferenceEncodeFailed;
        }
        return status;
    }
};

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

    try verifyMixed(allocator, out, reference);
    try out.flush();
    try verifyFallback(allocator, out, &runtime);
    try out.flush();
    try @import("sequence_literals_matrix.zig").verify(allocator, out, runtime);
}

fn verifyMixed(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference) !void {
    const reference_wire = try reference.encodeMixedAlloc(allocator);
    defer allocator.free(reference_wire);
    try verifyFrame(reference_wire, mixed_plain.len, false, &mixed_blocks);
    const vort_plain = try zstd.decodeFrameAllocWithOptions(allocator, reference_wire, .{
        .expected_output_len = mixed_plain.len,
        .max_block_size = block_size,
    });
    defer allocator.free(vort_plain);
    try std.testing.expectEqualSlices(u8, mixed_plain, vort_plain);

    const vort_wire = try encodeVort(allocator, mixed_literals, &mixed_sequences, mixed_plain.len, false);
    defer allocator.free(vort_wire);
    try verifyFrame(vort_wire, mixed_plain.len, false, &mixed_blocks);
    var reference_plain: [mixed_plain.len]u8 = undefined;
    try reference.runtime.decode(vort_wire, &reference_plain);
    try std.testing.expectEqualSlices(u8, mixed_plain, &reference_plain);

    try out.print("case=mixed_lz77 literals={d} decoded={d} compressed_blocks={d} vort_bytes={d} libzstd_bytes={d}\n", .{
        mixed_literals.len, mixed_plain.len, mixed_blocks.len, vort_wire.len, reference_wire.len,
    });
}

fn verifyFallback(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *const libzstd.Runtime) !void {
    // An incompressible tiny block draws its match from the second block.
    const raw_literals = "x!";
    const raw_plain = raw_literals ++ second_plain[0..3];
    const rle_literal = "Z";
    const rle_plain = rle_literal ** 64;
    const literals = mixed_literals ++ raw_literals ++ rle_literal;
    const plain = mixed_plain ++ raw_plain ++ rle_plain;
    const sequences = mixed_sequences ++ [_]zstd.ExternalSequence{
        .{ .literal_len = raw_literals.len, .match_len = raw_plain.len - raw_literals.len, .offset = second_plain.len + raw_literals.len },
        .{},
        .{ .literal_len = rle_literal.len, .match_len = rle_plain.len - rle_literal.len, .offset = 1 },
        .{},
    };
    const blocks = mixed_blocks ++ [_]zstd.NativeBlockType{ .raw, .rle };
    const wire = try encodeVort(allocator, literals, &sequences, plain.len, true);
    defer allocator.free(wire);
    try verifyFrame(wire, plain.len, true, &blocks);

    var decoded: [plain.len]u8 = undefined;
    try runtime.decode(wire, &decoded);
    try std.testing.expectEqualSlices(u8, plain, &decoded);
    wire[wire.len - 1] ^= 1;
    try std.testing.expectError(error.ReferenceDecodeFailed, runtime.decode(wire, &decoded));
    try out.print("case=checksum_raw_rle literals={d} decoded={d} blocks=compressed,compressed,raw,rle vort_bytes={d} decoded_by=libzstd\n", .{
        literals.len, plain.len, wire.len,
    });
}

fn encodeVort(allocator: std.mem.Allocator, literals: []const u8, sequences: []const zstd.ExternalSequence, decoded_len: usize, checksum: bool) ![]u8 {
    const input = try allocator.dupe(u8, literals);
    defer allocator.free(input);
    const options: zstd.SequenceLiteralsOptions = .{
        .expected_decoded_len = decoded_len,
        .content_checksum = checksum,
        .window_log = window_log,
        .block_size_max = block_size,
    };
    const wire = try zstd.encodeFrameFromSequencesAndLiteralsAlloc(allocator, input, sequences, options);
    errdefer allocator.free(wire);
    try std.testing.expectEqualSlices(u8, literals, input);
    return wire;
}

fn verifyFrame(wire: []const u8, decoded_len: usize, checksum: bool, expected_blocks: []const zstd.NativeBlockType) !void {
    var blocks = try zstd.iterateNativeFrameBlocks(wire);
    try std.testing.expectEqual(@as(?u64, decoded_len), blocks.header.content_size);
    try std.testing.expectEqual(checksum, blocks.header.has_checksum);
    for (expected_blocks, 0..) |expected, index| {
        const block = (try blocks.next()) orelse return error.MissingBlock;
        try std.testing.expectEqual(expected, block.block_type);
        if (index < mixed_blocks.len) {
            const modes = try zstd.inspectNativeFrameBlockSequenceModes(wire, block);
            const literal_sizes = [_]usize{ first_literals.len, second_literals.len };
            const match_counts = [_]usize{ 1, 2 };
            try std.testing.expectEqual(literal_sizes[index], modes.regenerated_literals_size);
            try std.testing.expectEqual(match_counts[index], modes.sequence_count);
        }
    }
    try std.testing.expect((try blocks.next()) == null);
    try std.testing.expectEqual(wire.len, blocks.next_header_offset);
}
