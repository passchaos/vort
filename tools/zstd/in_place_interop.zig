//! Validate suffix-loaded Zstd decoding against libzstd 1.6.0.
const std = @import("std");
const zstd = @import("vort").zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const DecompressionMargin = *const fn ([*]const u8, usize) callconv(.c) usize;
const FindDecompressedSize = *const fn ([*]const u8, usize) callconv(.c) c_ulonglong;
const reference_version = "1.6.0";
const content_size_unknown = std.math.maxInt(c_ulonglong);

const skip_empty = "\x51\x2a\x4d\x18\x00\x00\x00\x00";
const skip_metadata = "\x50\x2a\x4d\x18\x04\x00\x00\x00meta";
const skip_trailing = "\x5f\x2a\x4d\x18\x04\x00\x00\x00tail";
const skip_len = skip_empty.len + skip_metadata.len + skip_trailing.len;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const flag = args.next() orelse return error.MissingReferenceLibrary;
    if (!std.mem.eql(u8, flag, "--libzstd")) return error.UnknownArgument;
    const library_path = args.next() orelse return error.MissingReferenceLibrary;
    if (args.next() != null) return error.UnknownArgument;

    var runtime = try Runtime.openPath(library_path);
    defer runtime.deinit();
    if (!std.mem.eql(u8, runtime.version(), reference_version)) {
        std.debug.print("Expected libzstd {s}, loaded {s} from {s}\n", .{ reference_version, runtime.version(), library_path });
        return error.ReferenceVersionMismatch;
    }
    const margin = runtime.library.lookup(DecompressionMargin, "ZSTD_decompressionMargin") orelse return error.ReferenceUnavailable;
    const decoded_size = runtime.library.lookup(FindDecompressedSize, "ZSTD_findDecompressedSize") orelse return error.ReferenceUnavailable;
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const out = &stdout.interface;
    try out.print("libzstd={s} path={s}\n", .{ runtime.version(), library_path });
    try out.flush();

    const first_len = 192 * 1024;
    const second_len = 96 * 1024;
    const plain = try allocator.alloc(u8, first_len + second_len);
    defer allocator.free(plain);
    fillRandom(plain[0..first_len]);
    @memset(plain[first_len..], 'Q');
    const first = try runtime.encodeAlloc(allocator, plain[0..first_len], 3);
    defer allocator.free(first);
    const second = try runtime.encodeAdvancedAlloc(allocator, plain[first_len..], .{ .checksum = true });
    defer allocator.free(second);
    const joined = try std.mem.concat(allocator, u8, &.{ first, second });
    defer allocator.free(joined);
    const joined_skippable = try std.mem.concat(allocator, u8, &.{ skip_empty, first, skip_metadata, second, skip_trailing });
    defer allocator.free(joined_skippable);
    const unskipped_margin = margin(joined.ptr, joined.len);
    const skipped_margin = margin(joined_skippable.ptr, joined_skippable.len);
    if (runtime.is_error(unskipped_margin) != 0 or runtime.is_error(skipped_margin) != 0 or
        skipped_margin != unskipped_margin + skip_len)
        return error.ReferenceSkippableMarginMismatch;
    try verify(allocator, out, runtime, margin, decoded_size, .{
        .name = "two_data_frames_with_three_skippable",
        .wire = joined_skippable,
        .plain = plain,
        .require_overlap = true,
    });

    // Two incompressible 64 KiB blocks followed by repetitive data preserve
    // overlap at both libraries' capacities, even with content size disabled.
    const unknown_plain = plain[64 * 1024 ..][0 .. 192 * 1024];
    const unknown = try runtime.encodeAdvancedAlloc(allocator, unknown_plain, .{
        .content_size = false,
        .checksum = true,
        .window_log = 16,
    });
    defer allocator.free(unknown);
    try verify(allocator, out, runtime, margin, decoded_size, .{
        .name = "unknown_content_size_checksum_window16",
        .wire = unknown,
        .plain = unknown_plain,
        .unknown_content_size = true,
        .require_overlap = true,
    });

    const empty = try runtime.encodeAdvancedAlloc(allocator, "", .{ .checksum = true });
    defer allocator.free(empty);
    try verify(allocator, out, runtime, margin, decoded_size, .{
        .name = "empty_data_frame_checksum",
        .wire = empty,
        .plain = "",
    });
    try verify(allocator, out, runtime, margin, decoded_size, .{
        .name = "skippable_only",
        .wire = skip_empty ++ skip_metadata ++ skip_trailing,
        .plain = "",
    });
    try out.print("skippable_margin_delta={d} status=ok\n", .{skip_len});
    try out.flush();
}

const Fixture = struct {
    name: []const u8,
    wire: []const u8,
    plain: []const u8,
    unknown_content_size: bool = false,
    require_overlap: bool = false,
};

fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: Runtime, margin: DecompressionMargin, decoded_size: FindDecompressedSize, fixture: Fixture) !void {
    errdefer std.debug.print("Fixture failed: {s}\n", .{fixture.name});
    const expected_size: c_ulonglong = if (fixture.unknown_content_size) content_size_unknown else fixture.plain.len;
    if (decoded_size(fixture.wire.ptr, fixture.wire.len) != expected_size) return error.ReferenceContentSizeMismatch;
    const reference_margin = margin(fixture.wire.ptr, fixture.wire.len);
    if (runtime.is_error(reference_margin) != 0) return error.ReferenceMarginFailed;
    const reference_capacity = try std.math.add(usize, fixture.plain.len, reference_margin);
    const reference = try GuardedBuffer.init(allocator, reference_capacity, fixture.wire);
    defer allocator.free(reference.storage);
    const reference_written = runtime.decompress(reference.buffer().ptr, reference_capacity, reference.wire().ptr, fixture.wire.len);
    if (runtime.is_error(reference_written) != 0) return error.ReferenceDecodeFailed;
    if (reference_written != fixture.plain.len) return error.ReferenceSizeMismatch;
    try reference.checkOutput(fixture.plain);

    const layout = try zstd.inspectFrameInPlace(fixture.wire, .{});
    if (layout.decoded_len != fixture.plain.len or layout.required_buffer_len < layout.decoded_len or
        layout.margin() != layout.required_buffer_len - layout.decoded_len)
        return error.InPlaceLayoutMismatch;
    const vort = try GuardedBuffer.init(allocator, layout.required_buffer_len, fixture.wire);
    defer allocator.free(vort.storage);
    const written = try zstd.decodeFrameInPlace(vort.buffer(), fixture.wire.len, .{});
    if (written != fixture.plain.len) return error.InPlaceSizeMismatch;
    try vort.checkOutput(fixture.plain);

    const vort_overlap = fixture.plain.len -| vort.input_start;
    const reference_overlap = fixture.plain.len -| reference.input_start;
    if (fixture.require_overlap and (vort_overlap == 0 or reference_overlap == 0)) return error.FixtureDoesNotOverlap;
    const short_capacity = layout.required_buffer_len - 1;
    const short_expected: zstd.Error = if (short_capacity >= fixture.wire.len) error.OutputTooSmall else error.TruncatedFrame;
    const short = try GuardedBuffer.init(allocator, @max(short_capacity, fixture.wire.len), fixture.wire);
    defer allocator.free(short.storage);
    if (zstd.decodeFrameInPlace(short.buffer()[0..short_capacity], fixture.wire.len, .{})) |_| {
        return error.ShortBufferAccepted;
    } else |err| {
        if (err != short_expected) return err;
    }
    try short.checkGuards();
    if (!std.mem.allEqual(u8, short.buffer()[0..short.input_start], GuardedBuffer.marker) or
        !std.mem.eql(u8, short.wire(), fixture.wire)) return error.ShortBufferChanged;

    try out.print("case={s} decoded={d} wire={d} vort_capacity={d} vort_margin={d} vort_overlap={d} libzstd_capacity={d} libzstd_margin={d} libzstd_overlap={d} one_short_error={s}\n", .{
        fixture.name,       fixture.plain.len, fixture.wire.len,  layout.required_buffer_len, layout.margin(), vort_overlap,
        reference_capacity, reference_margin,  reference_overlap, @errorName(short_expected),
    });
    try out.flush();
}

const GuardedBuffer = struct {
    const guard_len = 16;
    const marker = 0xa5;

    storage: []u8,
    input_start: usize,

    fn init(allocator: std.mem.Allocator, capacity: usize, encoded: []const u8) !GuardedBuffer {
        if (capacity < encoded.len) return error.BufferTooSmallForEncodedFixture;
        const result: GuardedBuffer = .{
            .storage = try allocator.alloc(u8, try std.math.add(usize, capacity, 2 * guard_len)),
            .input_start = capacity - encoded.len,
        };
        @memset(result.storage, marker);
        @memcpy(result.buffer()[result.input_start..], encoded);
        return result;
    }

    fn buffer(self: GuardedBuffer) []u8 {
        return self.storage[guard_len .. self.storage.len - guard_len];
    }

    fn wire(self: GuardedBuffer) []const u8 {
        return self.buffer()[self.input_start..];
    }

    fn checkGuards(self: GuardedBuffer) !void {
        if (!std.mem.allEqual(u8, self.storage[0..guard_len], marker) or
            !std.mem.allEqual(u8, self.storage[self.storage.len - guard_len ..], marker))
            return error.CallerGuardChanged;
    }

    fn checkOutput(self: GuardedBuffer, plain: []const u8) !void {
        try self.checkGuards();
        if (!std.mem.eql(u8, self.buffer()[0..plain.len], plain)) return error.PlaintextMismatch;
    }
};

fn fillRandom(bytes: []u8) void {
    var state: u32 = 0x8643ef10;
    for (bytes) |*byte| {
        state = state *% 1664525 +% 1013904223;
        byte.* = @truncate(state >> 24);
    }
}
