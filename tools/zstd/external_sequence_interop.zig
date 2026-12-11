//! Cross-decode externally parsed Zstd frames with Vort and libzstd 1.6.0.
const std = @import("std");
const zstd = @import("vort").zstd;
const libzstd = @import("libzstd_runtime.zig");

const reference_version = "1.6.0";
const block_size = 1024;
const window_log = 11;

const Reference = struct {
    const GetErrorCodeFn = *const fn (usize) callconv(.c) c_int;
    const external_sequences_invalid = 107;

    // Experimental parameter numbers come from zstd.h in libzstd 1.6.0.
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
    get_error_code: GetErrorCodeFn,

    fn init(runtime: *libzstd.Runtime) !Reference {
        return .{
            .runtime = runtime,
            .get_error_code = runtime.library.lookup(GetErrorCodeFn, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable,
        };
    }

    fn encodeAlloc(self: Reference, allocator: std.mem.Allocator, fixture: Fixture) ![]u8 {
        const context = self.runtime.create_cctx() orelse return error.ReferenceUnavailable;
        defer _ = self.runtime.free_cctx(context);
        try self.setParameter(context, .window_log, window_log);
        try self.setParameter(context, .min_match, 3);
        try self.setParameter(context, .content_size, @intFromBool(fixture.include_content_size));
        try self.setParameter(context, .checksum, 1);
        try self.setParameter(context, .block_delimiters, @intFromBool(fixture.explicit_delimiters));
        try self.setParameter(context, .validate_sequences, 1);
        try self.setParameter(context, .max_block_size, block_size);
        if (fixture.raw_dictionary) |dictionary| {
            const load = self.runtime.cctx_load_dictionary orelse return error.ReferenceUnavailable;
            const status = load(context, dictionary.ptr, dictionary.len);
            if (self.runtime.is_error(status) != 0) return error.ReferenceDictionaryLoadFailed;
        }

        const sequences = try allocator.alloc(libzstd.Sequence, fixture.sequences.len);
        defer allocator.free(sequences);
        for (sequences, fixture.sequences) |*output, input| {
            output.* = .{
                .offset = @intCast(input.offset),
                .literal_length = @intCast(input.literal_len),
                .match_length = @intCast(input.match_len),
            };
        }

        const bound = self.runtime.compress_bound(fixture.plain.len);
        if (self.runtime.is_error(bound) != 0) return error.ReferenceEncodeFailed;
        const encoded = try allocator.alloc(u8, bound);
        errdefer allocator.free(encoded);
        const written = self.runtime.compress_sequences(context, encoded.ptr, encoded.len, sequences.ptr, sequences.len, fixture.plain.ptr, fixture.plain.len);
        if (self.runtime.is_error(written) != 0) {
            if (self.get_error_code(written) == external_sequences_invalid) return error.ReferenceInvalidExternalSequences;
            return error.ReferenceEncodeFailed;
        }
        return allocator.realloc(encoded, written);
    }

    fn setParameter(self: Reference, context: *anyopaque, parameter: Parameter, value: c_int) !void {
        const status = self.runtime.cctx_set_parameter(context, @intFromEnum(parameter), value);
        if (self.runtime.is_error(status) != 0) {
            std.debug.print("libzstd rejected {s}={d} (error {d})\n", .{ @tagName(parameter), value, self.get_error_code(status) });
            return error.ReferenceParameterRejected;
        }
    }
};

const Fixture = struct {
    name: []const u8,
    plain: []const u8,
    sequences: []const zstd.ExternalSequence,
    explicit_delimiters: bool = true,
    include_content_size: bool = true,
    raw_dictionary: ?[]const u8 = null,
    dictionary_match_beyond_window: bool = false,
    vort_blocks: usize = 1,
    minimum_compressed_blocks: usize = 1,

    fn dictionary(self: Fixture) ?zstd.NativeDictionary {
        const bytes = self.raw_dictionary orelse return null;
        return zstd.NativeDictionary.initRawContent(bytes);
    }

    fn encodeVort(self: Fixture, allocator: std.mem.Allocator) ![]u8 {
        return zstd.encodeFrameFromSequencesAlloc(allocator, self.plain, self.sequences, .{
            .block_delimiters = if (self.explicit_delimiters) .explicit else .implicit,
            .dictionary = self.dictionary(),
            .block_size_max = block_size,
            .window_log = window_log,
            .include_content_size = self.include_content_size,
            .content_checksum = true,
        });
    }
};

const explicit_first_block = "abc" ** 340 ++ "TAIL";
const explicit_last_literals = "END!";
const raw_dictionary = "raw-interop!";
const far_literals = "far literal ";
const far_match = "abacabadabra2009" ** 24;
const far_tail = "suffix";
const far_offset = (1 << window_log) + 431;
// Keep the entire matching region before the final 2 KiB of dictionary bytes.
const far_dictionary = "unused" ** 96 ++ far_match ++ "~" ** (far_offset - far_literals.len - far_match.len);

const valid_fixtures = [_]Fixture{
    .{
        .name = "implicit_split_match",
        // Vort places the final byte of the match at the start of the third
        // block, where it joins the literals. libzstd can move the boundary.
        .plain = "abc" ** 683 ++ "unique trailing literals",
        .sequences = &.{.{ .literal_len = 3, .match_len = 2046, .offset = 3 }},
        .explicit_delimiters = false,
        .include_content_size = false,
        .vort_blocks = 3,
        .minimum_compressed_blocks = 2,
    },
    .{
        .name = "explicit_two_blocks",
        .plain = explicit_first_block ++ explicit_first_block[0 .. block_size - explicit_last_literals.len] ++ explicit_last_literals,
        .sequences = &.{
            .{ .literal_len = 3, .match_len = 1017, .offset = 3 },
            .{ .literal_len = 4 },
            .{ .match_len = block_size - explicit_last_literals.len, .offset = block_size },
            .{ .literal_len = explicit_last_literals.len },
        },
        .vort_blocks = 2,
        .minimum_compressed_blocks = 2,
    },
    .{
        .name = "raw_dictionary_into_output",
        .plain = raw_dictionary ** 32 ++ "tail",
        .sequences = &.{
            .{ .match_len = raw_dictionary.len * 32, .offset = raw_dictionary.len },
            .{ .literal_len = 4 },
        },
        .raw_dictionary = raw_dictionary,
    },
    .{
        .name = "raw_dictionary_beyond_window",
        .plain = far_literals ++ far_match ++ far_tail,
        .sequences = &.{
            .{ .literal_len = far_literals.len, .match_len = far_match.len, .offset = far_offset },
            .{ .literal_len = far_tail.len },
        },
        .include_content_size = false,
        .raw_dictionary = far_dictionary,
        .dictionary_match_beyond_window = true,
    },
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

    for (valid_fixtures) |fixture| {
        verifyRoundTrip(allocator, out, reference, fixture) catch |err| {
            std.debug.print("External sequence fixture {s} failed\n", .{fixture.name});
            return err;
        };
        try out.flush();
    }
    try verifyRejections(allocator, out, reference);
    try out.flush();
}

fn verifyRoundTrip(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference, fixture: Fixture) !void {
    const vort_wire = try fixture.encodeVort(allocator);
    defer allocator.free(vort_wire);
    const reference_wire = try reference.encodeAlloc(allocator, fixture);
    defer allocator.free(reference_wire);

    const vort_blocks = try verifyFrame(vort_wire, fixture.vort_blocks, fixture);
    const reference_blocks = try verifyFrame(reference_wire, if (fixture.explicit_delimiters) fixture.vort_blocks else null, fixture);

    const vort_plain = try zstd.decodeFrameAllocWithOptions(allocator, reference_wire, .{
        .expected_output_len = fixture.plain.len,
        .max_block_size = block_size,
        .dictionary = fixture.dictionary(),
    });
    defer allocator.free(vort_plain);
    try std.testing.expectEqualSlices(u8, fixture.plain, vort_plain);

    const reference_plain = try allocator.alloc(u8, fixture.plain.len);
    defer allocator.free(reference_plain);
    if (fixture.raw_dictionary) |dictionary| {
        try std.testing.expectError(error.ReferenceDecodeFailed, reference.runtime.decode(vort_wire, reference_plain));
        try reference.runtime.decodeUsingDict(vort_wire, reference_plain, dictionary);
    } else {
        try reference.runtime.decode(vort_wire, reference_plain);
    }
    try std.testing.expectEqualSlices(u8, fixture.plain, reference_plain);

    try out.print("case={s} input_bytes={d} vort_bytes={d} vort_blocks={d} libzstd_bytes={d} libzstd_blocks={d}\n", .{
        fixture.name, fixture.plain.len, vort_wire.len, vort_blocks, reference_wire.len, reference_blocks,
    });
}

fn verifyFrame(wire: []const u8, expected_block_count: ?usize, fixture: Fixture) !usize {
    var blocks = try zstd.iterateNativeFrameBlocks(wire);
    const expected_size: ?u64 = if (fixture.include_content_size) fixture.plain.len else null;
    try std.testing.expectEqual(expected_size, blocks.header.content_size);
    try std.testing.expect(blocks.header.has_checksum);
    try std.testing.expectEqual(@as(u32, 0), blocks.header.dictionary_id);
    if (fixture.dictionary_match_beyond_window) {
        const first_match = fixture.sequences[0];
        try std.testing.expect(first_match.literal_len < blocks.header.window_size);
        try std.testing.expect(first_match.offset > blocks.header.window_size);
    }

    var block_count: usize = 0;
    var compressed_blocks: usize = 0;
    while (try blocks.next()) |block| {
        block_count += 1;
        if (block.block_type == .compressed) compressed_blocks += 1;
    }
    try std.testing.expectEqual(wire.len, blocks.next_header_offset);
    if (expected_block_count) |expected| try std.testing.expectEqual(expected, block_count);
    try std.testing.expect(compressed_blocks >= fixture.minimum_compressed_blocks);
    return block_count;
}

fn verifyRejections(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference) !void {
    const invalid_offset: Fixture = .{
        .name = "invalid_offset",
        .plain = "abc" ** 5,
        .sequences = &.{ .{ .literal_len = 3, .match_len = 12, .offset = 1024 }, .{} },
    };
    try expectRejected(allocator, error.ReferenceInvalidExternalSequences, reference.encodeAlloc(allocator, invalid_offset));
    try expectRejected(allocator, error.InvalidMatch, invalid_offset.encodeVort(allocator));
    try out.print("case={s} rejected_by=vort,libzstd\n", .{invalid_offset.name});

    // libzstd validates sequence bounds without promising comparison with src.
    const inconsistent_match: Fixture = .{
        .name = "inconsistent_match",
        .plain = "abcXbcabcabcabc",
        .sequences = &.{ .{ .literal_len = 3, .match_len = 12, .offset = 3 }, .{} },
    };
    try expectRejected(allocator, error.InvalidMatch, inconsistent_match.encodeVort(allocator));
    try out.print("case={s} rejected_by=vort\n", .{inconsistent_match.name});
}

fn expectRejected(allocator: std.mem.Allocator, expected: anyerror, result: anyerror![]u8) !void {
    if (result) |wire| {
        allocator.free(wire);
        return error.UnexpectedSuccessfulEncode;
    } else |actual| {
        try std.testing.expectEqual(expected, actual);
    }
}
