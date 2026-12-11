//! Compare Vort's structural Zstd frame scans with libzstd 1.6.0.
const std = @import("std");
const vort = @import("vort");
const zstd = vort.zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const reference_version = "1.6.0";
const content_size_unknown = std.math.maxInt(c_ulonglong);
const content_size_error = content_size_unknown - 1;
const input_prefix = "padding";
const invalid_suffix = "\xde\xad\xbe\xef";
const skip_empty = "\x51\x2a\x4d\x18\x00\x00\x00\x00";
const skip_payload = "meta";
const skip_metadata = "\x5d\x2a\x4d\x18\x04\x00\x00\x00" ++ skip_payload;
const raw_rle_wire =
    "\x28\xb5\x2f\xfd\x00\x00" ++ // No content size, 1 KiB window.
    "\x18\x00\x00raw" ++ // Raw block of three bytes.
    "\x63\x00\x00!"; // Final RLE block of 12 bytes.
const raw_rle_plain = "raw" ++ "!" ** 12;

const Reference = struct {
    const FrameSize = *const fn ([*]const u8, usize) callconv(.c) usize;
    const DecodedSize = *const fn ([*]const u8, usize) callconv(.c) c_ulonglong;
    const DictionaryId = *const fn ([*]const u8, usize) callconv(.c) c_uint;

    runtime: *Runtime,
    frame_size: FrameSize,
    decoded_size: DecodedSize,
    decoded_bound: DecodedSize,
    dictionary_id: DictionaryId,

    fn init(runtime: *Runtime) !Reference {
        return .{
            .runtime = runtime,
            .frame_size = runtime.library.lookup(FrameSize, "ZSTD_findFrameCompressedSize") orelse return error.ReferenceUnavailable,
            .decoded_size = runtime.library.lookup(DecodedSize, "ZSTD_findDecompressedSize") orelse return error.ReferenceUnavailable,
            .decoded_bound = runtime.library.lookup(DecodedSize, "ZSTD_decompressBound") orelse return error.ReferenceUnavailable,
            .dictionary_id = runtime.library.lookup(DictionaryId, "ZSTD_getDictID_fromFrame") orelse return error.ReferenceUnavailable,
        };
    }

    fn decodedSize(self: Reference, wire: []const u8) !?u64 {
        return switch (self.decoded_size(wire.ptr, wire.len)) {
            content_size_unknown => null,
            content_size_error => error.ReferenceContentSizeFailed,
            else => |size| @intCast(size),
        };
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

    var runtime = try Runtime.openPath(library_path);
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

    const known_plain = "known frame";
    const known = try runtime.encodeAdvancedAlloc(allocator, known_plain, .{ .checksum = true });
    defer allocator.free(known);
    const empty = try runtime.encodeAdvancedAlloc(allocator, "", .{ .checksum = true });
    defer allocator.free(empty);
    const window = 64 * 1024;
    const unknown_options: Runtime.AdvancedOptions = .{ .content_size = false, .checksum = true, .window_log = 16 };
    const compressed_plain = try allocator.alloc(u8, 100_000);
    defer allocator.free(compressed_plain);
    for (compressed_plain, 0..) |*byte, i| byte.* = 'A' + @as(u8, @intCast(i % 3));
    const compressed = try runtime.encodeAdvancedAlloc(allocator, compressed_plain, unknown_options);
    defer allocator.free(compressed);
    const mixed_plain = try allocator.dupe(u8, compressed_plain[0 .. window + 3211]);
    defer allocator.free(mixed_plain);
    var random = std.Random.DefaultPrng.init(0x4f3ac238);
    random.random().bytes(mixed_plain[window..]);
    const mixed = try runtime.encodeAdvancedAlloc(allocator, mixed_plain, unknown_options);
    defer allocator.free(mixed);

    for ([_]Frame{
        .{ .name = "declared_checksum", .wire = known, .plain = known_plain },
        .{ .name = "empty_checksum", .wire = empty, .plain = "" },
        .{ .name = "compressed_unknown_checksum", .wire = compressed, .plain = compressed_plain, .size = .unknown },
        .{ .name = "mixed_unknown_checksum", .wire = mixed, .plain = mixed_plain, .size = .unknown, .tighter_bound = window + 3211 },
        .{ .name = "raw_rle_unknown", .wire = raw_rle_wire, .plain = raw_rle_plain, .size = .inferable, .tighter_bound = raw_rle_plain.len },
        .{ .name = "skippable_empty", .wire = skip_empty, .plain = "", .skippable = true },
        .{ .name = "skippable_metadata", .wire = skip_metadata, .plain = "", .skippable = true },
    }) |fixture| try verifyFrame(allocator, out, reference, fixture);

    const dictionary = try trainDictionary(allocator, runtime);
    defer allocator.free(dictionary);
    const dictionary_plain = "service=vort region=3 status=complete fixture=frame-scan key=10\n" ** 4;
    const dictionary_frame = try runtime.encodeUsingDictAlloc(allocator, dictionary_plain, dictionary, 3);
    defer allocator.free(dictionary_frame);
    try verifyFrame(allocator, out, reference, .{
        .name = "dictionary_id",
        .wire = dictionary_frame,
        .plain = dictionary_plain,
        .dictionary = dictionary,
    });

    try verifyStream(allocator, out, reference, .{
        .name = "unknown_then_skippable_then_declared",
        .parts = &.{ compressed, skip_metadata, known },
        .first_frame_len = compressed.len,
        .data_frames = 2,
        .skippable_frames = 1,
        .skippable_bytes = skip_payload.len,
        .plain_len = compressed_plain.len + known_plain.len,
    });
    try verifyStream(allocator, out, reference, .{
        .name = "leading_and_trailing_skippables",
        .parts = &.{ skip_empty, known, empty, skip_metadata },
        .first_frame_len = skip_empty.len,
        .data_frames = 2,
        .skippable_frames = 2,
        .skippable_bytes = skip_payload.len,
        .plain_len = known_plain.len,
    });
    try verifyStream(allocator, out, reference, .{
        .name = "skippable_only",
        .parts = &.{ skip_empty, skip_metadata },
        .first_frame_len = skip_empty.len,
        .data_frames = 0,
        .skippable_frames = 2,
        .skippable_bytes = skip_payload.len,
        .plain_len = 0,
    });
}

const Frame = struct {
    name: []const u8,
    wire: []const u8,
    plain: []const u8,
    size: enum { declared, unknown, inferable } = .declared,
    tighter_bound: ?u64 = null,
    skippable: bool = false,
    dictionary: ?[]const u8 = null,
};

fn verifyFrame(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference, fixture: Frame) !void {
    const expectEqual = std.testing.expectEqual;
    errdefer std.debug.print("Frame fixture failed: {s}\n", .{fixture.name});
    const input = try std.mem.concat(allocator, u8, &.{ input_prefix, fixture.wire, invalid_suffix });
    defer allocator.free(input);
    const wire = input[input_prefix.len..][0..fixture.wire.len];
    const with_suffix = input[input_prefix.len..];
    var source_context: vort.SliceByteSource = .{ .bytes = input };
    var source = source_context.source();
    source.max_read_size = 3;

    const output = try allocator.alloc(u8, fixture.plain.len);
    defer allocator.free(output);
    const dictionary_id = if (fixture.dictionary) |dictionary| id: {
        try reference.runtime.decodeUsingDict(wire, output, dictionary);
        break :id reference.runtime.dictionaryId(dictionary) orelse return error.ReferenceDictionaryIdMissing;
    } else id: {
        try reference.runtime.decode(wire, output);
        break :id 0;
    };
    try std.testing.expectEqualSlices(u8, fixture.plain, output);
    // libzstd exposes the skippable magic variant through its dictID field.
    if (!fixture.skippable) try expectEqual(dictionary_id, reference.dictionary_id(wire.ptr, wire.len));
    const decoded_size = try reference.decodedSize(wire);
    const plain_len: u64 = fixture.plain.len;
    try expectEqual(if (fixture.size == .declared) @as(?u64, plain_len) else null, decoded_size);
    const reference_bound = reference.decoded_bound(wire.ptr, wire.len);
    if (reference_bound == content_size_error or reference_bound < plain_len) return error.ReferenceBoundFailed;
    if (fixture.tighter_bound) |bound| {
        if (bound >= reference_bound) return error.ExpectedTighterBound;
    }

    const reference_len = reference.frame_size(with_suffix.ptr, with_suffix.len);
    try expectEqual(wire.len, reference_len);
    const scan = try zstd.scanFrame(with_suffix, .{});
    try expectEqual(reference_len, scan.encoded_len);
    const expected_kind: @TypeOf(scan.kind) = if (fixture.skippable) .skippable else .data;
    try expectEqual(expected_kind, scan.kind);
    try expectEqual(dictionary_id, scan.dictionary_id);
    try expectEqual(if (fixture.size == .unknown) null else @as(?u64, plain_len), scan.decoded_len);
    try expectEqual(fixture.tighter_bound orelse reference_bound, scan.decoded_bound);
    if (scan.decoded_bound < plain_len) return error.VortBoundBelowPlaintext;
    const source_scan = try zstd.scanSourceFrame(source, input_prefix.len, with_suffix.len, .{});
    try std.testing.expectEqualDeep(scan, source_scan);

    const truncated = wire[0 .. wire.len - 1];
    if (reference.runtime.is_error(reference.frame_size(truncated.ptr, truncated.len)) == 0 or
        reference.decoded_bound(truncated.ptr, truncated.len) != content_size_error)
        return error.ReferenceAcceptedTruncatedFrame;
    try std.testing.expectError(error.TruncatedFrame, zstd.scanFrame(truncated, .{}));
    try std.testing.expectError(error.TruncatedFrame, zstd.scanSourceFrame(source, input_prefix.len, truncated.len, .{}));
    try out.print("frame={s} wire={d} decoded={?d} vort_bound={d} libzstd_bound={d} dictionary_id={d} status=ok\n", .{
        fixture.name, scan.encoded_len, scan.decoded_len, scan.decoded_bound, reference_bound, dictionary_id,
    });
    try out.flush();
}

const Stream = struct {
    name: []const u8,
    parts: []const []const u8,
    first_frame_len: usize,
    data_frames: u64,
    skippable_frames: u64,
    skippable_bytes: u64,
    plain_len: u64,
};

fn verifyStream(allocator: std.mem.Allocator, out: *std.Io.Writer, reference: Reference, fixture: Stream) !void {
    const expectEqual = std.testing.expectEqual;
    errdefer std.debug.print("Stream fixture failed: {s}\n", .{fixture.name});
    const frames = try std.mem.concat(allocator, u8, fixture.parts);
    defer allocator.free(frames);
    const input = try std.mem.concat(allocator, u8, &.{ input_prefix, frames, invalid_suffix });
    defer allocator.free(input);
    const with_suffix = input[input_prefix.len..];
    const wire = with_suffix[0..frames.len];
    var source_context: vort.SliceByteSource = .{ .bytes = input };
    var source = source_context.source();
    source.max_read_size = 3;

    const reference_len = reference.frame_size(with_suffix.ptr, with_suffix.len);
    try expectEqual(fixture.first_frame_len, reference_len);
    try expectEqual(reference_len, (try zstd.scanFrame(with_suffix, .{})).encoded_len);
    try expectEqual(reference_len, (try zstd.scanSourceFrame(source, input_prefix.len, with_suffix.len, .{})).encoded_len);

    const decoded_size = try reference.decodedSize(wire);
    const reference_bound = reference.decoded_bound(wire.ptr, wire.len);
    if (reference_bound == content_size_error or reference_bound < fixture.plain_len) return error.ReferenceBoundFailed;
    const scan = try zstd.scanStream(wire, .{});
    try expectEqual(wire.len, scan.encoded_len);
    try expectEqual(decoded_size, scan.decoded_len);
    try expectEqual(reference_bound, scan.decoded_bound);
    try expectEqual(fixture.data_frames, scan.data_frames);
    try expectEqual(fixture.skippable_frames, scan.skippable_frames);
    try expectEqual(fixture.skippable_bytes, scan.skippable_bytes);
    try std.testing.expectEqualDeep(scan, try zstd.scanSourceStream(source, input_prefix.len, wire.len, .{}));

    if (reference.decoded_bound(with_suffix.ptr, with_suffix.len) != content_size_error)
        return error.ReferenceAcceptedInvalidSuffix;
    try std.testing.expectError(error.InvalidMagic, zstd.scanStream(with_suffix, .{}));
    try std.testing.expectError(error.InvalidMagic, zstd.scanSourceStream(source, input_prefix.len, with_suffix.len, .{}));
    const truncated = wire[0 .. wire.len - 1];
    if (reference.decoded_bound(truncated.ptr, truncated.len) != content_size_error)
        return error.ReferenceAcceptedTruncatedStream;
    try std.testing.expectError(error.TruncatedFrame, zstd.scanStream(truncated, .{}));
    try std.testing.expectError(error.TruncatedFrame, zstd.scanSourceStream(source, input_prefix.len, truncated.len, .{}));
    try out.print("stream={s} wire={d} decoded={?d} decoded_bound={d} data_frames={d} skippable_frames={d} status=ok\n", .{
        fixture.name, scan.encoded_len, scan.decoded_len, scan.decoded_bound, scan.data_frames, scan.skippable_frames,
    });
    try out.flush();
}

fn trainDictionary(allocator: std.mem.Allocator, runtime: Runtime) ![]u8 {
    var storage: [64][320]u8 = undefined;
    var samples: [storage.len][]const u8 = undefined;
    for (&storage, &samples, 0..) |*buffer, *sample, index| {
        const region = index % 7;
        sample.* = try std.fmt.bufPrint(buffer, "service=vort region={d} status=complete fixture=frame-scan key={d}\n" ** 4, .{
            region, index, region, index, region, index, region, index,
        });
    }
    return runtime.trainDictionaryAlloc(allocator, &samples, 1024);
}
