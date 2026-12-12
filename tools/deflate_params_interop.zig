const std = @import("std");
const vort = @import("vort");
const zlib = @import("zlib");
const source_sync = @import("deflate/source_sync_interop.zig");
const sync_point = @import("deflate_sync_point_interop.zig");

const tiny_output_len = 3;
const segment_len = 2_049;

const schedule = [_]vort.DeflateParams{
    .{ .level = 6, .strategy = .default },
    .{ .level = 1, .strategy = .default },
    .{ .level = 0, .strategy = .default },
    .{ .level = 6, .strategy = .default },
    .{ .level = 6, .strategy = .filtered },
    .{ .level = 6, .strategy = .huffman_only },
    .{ .level = 6, .strategy = .rle },
    .{ .level = 6, .strategy = .fixed },
    .{ .level = 6, .strategy = .default },
    .{ .level = 1, .strategy = .default },
    .{ .level = 3, .strategy = .default },
    .{ .level = 1, .strategy = .default },
    .{ .level = 4, .strategy = .default },
    .{ .level = 9, .strategy = .default },
    .{ .level = 4, .strategy = .default },
};

const Wrapper = enum {
    raw,
    zlib,
    gzip,

    fn name(self: Wrapper) []const u8 {
        return switch (self) {
            .raw => "raw",
            .zlib => "zlib",
            .gzip => "gzip",
        };
    }

    fn windowBits(self: Wrapper) c_int {
        return switch (self) {
            .raw => -15,
            .zlib => 15,
            .gzip => 15 + 16,
        };
    }
};

const Counts = struct {
    vort_to_libz: usize = 0,
    libz_to_vort: usize = 0,
    partial_vort_to_libz: usize = 0,
    partial_libz_to_vort: usize = 0,
    sync_vort_to_libz: usize = 0,
    sync_libz_to_vort: usize = 0,
    sync_buffered_cases: usize = 0,
    sync_source_cases: usize = 0,
    sync_libz_isize_rejections: usize = 0,
    params_changes: usize = 0,
    same_family_changes: usize = 0,
    vort_observed_changes: usize = 0,
    vort_boundary_requests: usize = 0,
    vort_tiny_steps: usize = 0,
    libz_tiny_calls: usize = 0,
    z_buf_errors: usize = 0,
    compressed_bytes: usize = 0,
};

pub fn main(init: std.process.Init) !void {
    var payload: [schedule.len * segment_len]u8 = undefined;
    fillPayload(&payload);

    var counts: Counts = .{};
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }) |wrapper| {
        const vort_wire = try encodeVort(init.gpa, wrapper, &payload, &counts);
        defer init.gpa.free(vort_wire);
        const libz_plain = try inflateLibz(init.gpa, wrapper, vort_wire, &counts);
        defer init.gpa.free(libz_plain);
        try expectEqual(wrapper, "vort-to-libz", &payload, libz_plain);
        counts.vort_to_libz += 1;
        counts.compressed_bytes += vort_wire.len;
        if (wrapper == .raw) {
            const profile = try vort.profileDeflateBlocks(vort_wire);
            if (profile.stored_blocks == 0 or profile.fixed_blocks == 0 or
                profile.dynamic_blocks == 0)
                return error.MissingVortBlockModeCoverage;
        }

        const libz_wire = try deflateLibz(init.gpa, wrapper, &payload, &counts);
        defer init.gpa.free(libz_wire);
        const vort_plain = try decodeVort(init.gpa, wrapper, libz_wire, payload.len);
        defer init.gpa.free(vort_plain);
        try expectEqual(wrapper, "libz-to-vort", &payload, vort_plain);
        counts.libz_to_vort += 1;
        counts.compressed_bytes += libz_wire.len;
    }

    const sync_first = "corrupted raw segment before inflateSync 0123456789\n" ** 29;
    const sync_second = "independent raw segment after inflateSync abcdefghijklmnopqrstuvwxyz\n" ** 31;
    const vort_sync_wire = try encodeVortFullFlush(
        init.gpa,
        sync_first,
        sync_second,
        &counts,
    );
    defer init.gpa.free(vort_sync_wire);
    const corrupt_vort_sync = try init.gpa.dupe(u8, vort_sync_wire);
    defer init.gpa.free(corrupt_vort_sync);
    corrupt_vort_sync[0] = (corrupt_vort_sync[0] & ~@as(u8, 0x06)) | 0x06;
    const libz_recovered = try inflateLibzSync(
        init.gpa,
        .raw,
        corrupt_vort_sync,
        &counts,
    );
    defer init.gpa.free(libz_recovered.plain);
    try expectEqual(.raw, "vort-full-to-libz-inflateSync", sync_second, libz_recovered.plain);
    counts.sync_vort_to_libz += 1;

    const libz_sync_wire = try deflateLibzFullFlush(
        init.gpa,
        .raw,
        "",
        sync_first,
        sync_second,
        &counts,
    );
    defer init.gpa.free(libz_sync_wire.bytes);
    libz_sync_wire.corrupt();
    const vort_recovered = try vort.decodeRawDeflateAfterSyncAlloc(
        init.gpa,
        libz_sync_wire.bytes,
    );
    defer vort_recovered.deinit(init.gpa);
    try expectEqual(.raw, "libz-full-to-vort-sync", sync_second, vort_recovered.bytes);
    if (vort_recovered.sync_point.resume_offset != libz_sync_wire.marker_end_offset or vort_recovered.input_read != libz_sync_wire.end_offset)
        return error.UnexpectedSyncProgress;
    counts.sync_libz_to_vort += 1;

    const delivered = "decoded history before the damaged block abcdefghijklmnopqrstuvwxyz\n" ** 27;
    const suffix = delivered ++ sync_second;
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }) |wrapper| {
        try verifySourceSync(init.gpa, wrapper, delivered, sync_first, suffix, &counts);
    }

    // The reserved fixed code makes Vort's bulk refill own the first two
    // marker bytes. Both reference libraries recover this same wire.
    const buffered_wire = "\x1a\x03junk\x00\x00\xff\xff\x01\x02\x00\xfd\xffok";
    const buffered_libz = try inflateLibzSync(init.gpa, .raw, buffered_wire, &counts);
    defer init.gpa.free(buffered_libz.plain);
    try expectEqual(.raw, "buffered-full-flush-libz", "ok", buffered_libz.plain);
    var buffered_decoder = vort.RawDeflateIncrementalFixedLiteralDecoder.init();
    var recovered: [2]u8 = undefined;
    if (buffered_decoder.step(buffered_wire, &recovered)) |_|
        return error.ExpectedCorruptPrefix
    else |err| {
        if (err != error.InvalidHuffmanCode) return err;
    }
    const accepted = try vort.core.stream_count.toLocal(buffered_decoder.total_input);
    const retained = try buffered_decoder.syncToFullFlush("");
    if (retained.found or retained.input_read != 0) return error.UnexpectedSyncProgress;
    const found = try buffered_decoder.syncToFullFlush(buffered_wire[accepted..]);
    if (!found.found or found.input_read != 2) return error.UnexpectedSyncProgress;
    const remaining = buffered_wire[accepted + found.input_read ..];
    const decoded = try buffered_decoder.step(remaining, &recovered);
    if (decoded.status != .done or decoded.progress.input_read != remaining.len) return error.UnexpectedSyncProgress;
    try expectEqual(.raw, "buffered-full-flush-vort", buffered_libz.plain, recovered[0..decoded.progress.output_written]);
    counts.sync_source_cases += try source_sync.verify(vort.RawDeflateSourceDecoder, .{}, buffered_wire, buffered_libz, error.InvalidHuffmanCode);
    counts.sync_buffered_cases += 1;
    const sync_points = try sync_point.verify();

    const partial_first = "Vort partial flush interoperability prefix 0123456789\n" ** 17;
    const partial_second = "Vort partial flush interoperability suffix abcdefghijklmnopqrstuvwxyz\n" ** 19;
    const partial_payload = partial_first ++ partial_second;
    inline for (.{ Wrapper.raw, Wrapper.zlib, Wrapper.gzip }) |wrapper| {
        const vort_wire = try encodeVortPartial(
            init.gpa,
            wrapper,
            partial_first,
            partial_second,
            &counts,
        );
        defer init.gpa.free(vort_wire);
        const libz_plain = try inflateLibz(init.gpa, wrapper, vort_wire, &counts);
        defer init.gpa.free(libz_plain);
        try expectEqual(wrapper, "vort-partial-to-libz", partial_payload, libz_plain);
        counts.partial_vort_to_libz += 1;
        counts.compressed_bytes += vort_wire.len;

        const libz_wire = try deflateLibzPartial(
            init.gpa,
            wrapper,
            partial_first,
            partial_second,
            &counts,
        );
        defer init.gpa.free(libz_wire);
        const vort_plain = try decodeVort(init.gpa, wrapper, libz_wire, partial_payload.len);
        defer init.gpa.free(vort_plain);
        try expectEqual(wrapper, "libz-partial-to-vort", partial_payload, vort_plain);
        counts.partial_libz_to_vort += 1;
        counts.compressed_bytes += libz_wire.len;
    }

    if (counts.z_buf_errors == 0) return error.MissingZBufErrorPressure;

    const version_pointer = zlib.zlibVersion();
    if (version_pointer == null) return error.ZlibFailure;
    const runtime_version = std.mem.span(version_pointer);
    var stdout_buffer: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try stdout.print(
        "deflate_params_interop_reference zlib_version={s}\n" ++
            "deflate_params_interop_ok cases={d} wrappers={d} params_changes={d} " ++
            "same_family_changes={d} vort_to_libz={d} libz_to_vort={d} " ++
            "partial_flush_cases={d} partial_vort_to_libz={d} partial_libz_to_vort={d} " ++
            "sync_recovery_cases={d} sync_vort_to_libz={d} sync_libz_to_vort={d} sync_buffered_cases={d} sync_source_cases={d} " ++
            "sync_libz_isize_rejections={d} " ++
            "vort_observed_changes={d} vort_boundary_requests={d} " ++
            "tiny_output_bytes={d} vort_tiny_steps={d} libz_tiny_calls={d} " ++
            "z_buf_errors={d} input_bytes_per_case={d} compressed_bytes={d} " ++
            "sync_point_fixtures={d} sync_point_splits={d}\n",
        .{
            runtime_version,
            counts.vort_to_libz + counts.libz_to_vort,
            std.meta.tags(Wrapper).len,
            counts.params_changes,
            counts.same_family_changes,
            counts.vort_to_libz,
            counts.libz_to_vort,
            counts.partial_vort_to_libz + counts.partial_libz_to_vort,
            counts.partial_vort_to_libz,
            counts.partial_libz_to_vort,
            counts.sync_vort_to_libz + counts.sync_libz_to_vort + counts.sync_buffered_cases + counts.sync_source_cases,
            counts.sync_vort_to_libz,
            counts.sync_libz_to_vort,
            counts.sync_buffered_cases,
            counts.sync_source_cases,
            counts.sync_libz_isize_rejections,
            counts.vort_observed_changes,
            counts.vort_boundary_requests,
            tiny_output_len,
            counts.vort_tiny_steps,
            counts.libz_tiny_calls,
            counts.z_buf_errors,
            payload.len,
            counts.compressed_bytes,
            sync_points.fixtures,
            sync_points.splits,
        },
    );
    try stdout.flush();
}

fn encodeVortFullFlush(
    allocator: std.mem.Allocator,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) ![]u8 {
    var encoder = vort.RawDeflateIncrementalFixedEncoder.init(allocator);
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    try feedVort(&encoder, first, allocator, &wire, counts);
    encoder.fullFlush();
    try drainVortBoundary(&encoder, allocator, &wire, counts, first.len);
    try feedVort(&encoder, second, allocator, &wire, counts);
    encoder.finish();
    try drainVortDone(&encoder, allocator, &wire, counts, second.len);
    return wire.toOwnedSlice(allocator);
}

fn drainVortBoundary(
    encoder: anytype,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
    iteration_limit: usize,
) !void {
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > iteration_limit * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        if (result.status == .need_input) return;
        if (result.status == .done or result.progress.output_written == 0)
            return error.NoProgress;
    }
}

fn drainVortDone(
    encoder: anytype,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
    iteration_limit: usize,
) !void {
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > iteration_limit * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        if (result.status == .done) return;
        if (result.progress.output_written == 0) return error.NoProgress;
    }
}

const FullFlushFixture = struct {
    bytes: []u8,
    damage_offset: usize,
    marker_end_offset: usize,
    end_offset: usize,

    fn corrupt(self: FullFlushFixture) void {
        // The preceding flush (or wrapper header) ends on a byte boundary.
        const first_byte = &self.bytes[self.damage_offset];
        first_byte.* = (first_byte.* & ~@as(u8, 0x06)) | 0x06;
    }
};

fn deflateLibzFullFlush(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    delivered: []const u8,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) !FullFlushFixture {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2_(&stream, 1, zlib.Z_DEFLATED, wrapper.windowBits(), 8, zlib.Z_DEFAULT_STRATEGY, zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) != zlib.Z_OK)
        return error.ZlibFailure;
    defer _ = zlib.deflateEnd(&stream);
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    const damage_offset: usize = if (delivered.len == 0) offset: {
        break :offset switch (wrapper) {
            .raw => 0,
            .zlib => 2,
            .gzip => 10,
        };
    } else offset: {
        try feedLibz(&stream, delivered, allocator, &wire, counts);
        try flushLibz(&stream, zlib.Z_SYNC_FLUSH, allocator, &wire);
        break :offset wire.items.len;
    };
    try feedLibz(&stream, first, allocator, &wire, counts);
    try flushLibz(&stream, zlib.Z_FULL_FLUSH, allocator, &wire);
    const marker_end_offset = wire.items.len;
    try expectEqual(wrapper, "libz-full-flush-marker", "\x00\x00\xff\xff", wire.items[marker_end_offset - 4 ..]);
    try feedLibz(&stream, second, allocator, &wire, counts);
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > second.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.deflate(&stream, zlib.Z_FINISH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_STREAM_END) break;
        if (result != zlib.Z_OK or written == 0) return error.ZlibFailure;
    }
    const end_offset = wire.items.len;
    try wire.appendSlice(allocator, "\x07bytes after the compressed stream");
    return .{
        .bytes = try wire.toOwnedSlice(allocator),
        .damage_offset = damage_offset,
        .marker_end_offset = marker_end_offset,
        .end_offset = end_offset,
    };
}

fn flushLibz(stream: *zlib.z_stream, mode: c_int, allocator: std.mem.Allocator, wire: *std.ArrayList(u8)) !void {
    // These short, compressible fixtures fit each entire flush in one call.
    var output: [256]u8 = undefined;
    stream.next_out = &output;
    stream.avail_out = output.len;
    if (zlib.deflate(stream, mode) != zlib.Z_OK or stream.avail_out == 0) return error.ZlibFailure;
    const written = output.len - @as(usize, @intCast(stream.avail_out));
    try wire.appendSlice(allocator, output[0..written]);
}

fn verifySourceSync(
    allocator: std.mem.Allocator,
    comptime wrapper: Wrapper,
    delivered: []const u8,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) !void {
    errdefer std.log.err("source inflateSync differential failed wrapper={s}", .{wrapper.name()});
    const fixture = try deflateLibzFullFlush(allocator, wrapper, delivered, first, second, counts);
    defer allocator.free(fixture.bytes);
    fixture.corrupt();
    const reference = try inflateLibzSync(allocator, wrapper, fixture.bytes, counts);
    defer allocator.free(reference.plain);
    if (reference.marker_end_offset != fixture.marker_end_offset or reference.input_read != fixture.end_offset or
        reference.output_before_sync != delivered.len)
        return error.UnexpectedLibzSyncProgress;
    try expectEqual(wrapper, "libz-before-sync", delivered, reference.plain[0..reference.output_before_sync]);
    try expectEqual(wrapper, "libz-after-sync", second, reference.plain[reference.output_before_sync..]);

    const Decoder = switch (wrapper) {
        .raw => vort.RawDeflateSourceDecoder,
        .zlib => vort.ZlibSourceDecoder,
        .gzip => vort.GzipSourceDecoder,
    };
    // Both decoders skip validation of the complete stream after recovery.
    const options: Decoder.Options = switch (wrapper) {
        .raw => .{},
        .zlib => .{ .decode = .{ .allow_trailing_data = true, .ignore_adler = true } },
        .gzip => .{ .decode = .{ .allow_trailing_data = true, .ignore_crc32 = true, .ignore_isize = true } },
    };
    counts.sync_source_cases += try source_sync.verify(Decoder, options, fixture.bytes, reference, error.InvalidDeflateBlockType);
    if (wrapper != .raw) {
        counts.sync_source_cases += try source_sync.verify(vort.ZlibOrGzipSourceDecoder, .{ .decode = .{
            .allow_trailing_data = true,
            .ignore_zlib_adler = wrapper == .zlib,
            .ignore_gzip_crc32 = wrapper == .gzip,
            .ignore_gzip_isize = wrapper == .gzip,
        } }, fixture.bytes, reference, error.InvalidDeflateBlockType);
    }
}

fn inflateLibzSync(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    wire: []const u8,
    counts: *Counts,
) !source_sync.Reference {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.inflateInit2_(&stream, wrapper.windowBits(), zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) != zlib.Z_OK)
        return error.ZlibFailure;
    defer _ = zlib.inflateEnd(&stream);
    stream.next_in = @constCast(wire.ptr);
    stream.avail_in = @intCast(wire.len);
    var plain: std.ArrayList(u8) = .empty;
    errdefer plain.deinit(allocator);
    while (true) {
        const before_input = stream.avail_in;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.inflate(&stream, zlib.Z_NO_FLUSH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try plain.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_DATA_ERROR) break;
        if (result != zlib.Z_OK) return error.ZlibFailure;
        if (before_input == stream.avail_in and written == 0) return error.NoProgress;
    }
    if (zlib.inflateSync(&stream) != zlib.Z_OK) return error.ZlibFailure;
    const marker_end_offset = wire.len - @as(usize, @intCast(stream.avail_in));
    const output_before_sync = plain.items.len;
    // Older zlib retains trailer validation across inflateSync.
    if (wrapper != .raw and zlib.inflateValidate(&stream, 0) != zlib.Z_OK) return error.ZlibFailure;

    while (true) {
        const before_input = stream.avail_in;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.inflate(&stream, zlib.Z_NO_FLUSH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try plain.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_STREAM_END) break;
        // zlib 1.2.11 consumes ISIZE and can reject it even with validation
        // disabled. The fixture still requires exact end and plaintext.
        if (result == zlib.Z_DATA_ERROR and wrapper == .gzip and stream.msg != null and
            std.mem.eql(u8, std.mem.span(stream.msg), "incorrect length check"))
        {
            counts.sync_libz_isize_rejections += 1;
            break;
        }
        if (result != zlib.Z_OK) return error.ZlibFailure;
        if (before_input == stream.avail_in and written == 0) return error.NoProgress;
    }
    const input_read = wire.len - @as(usize, @intCast(stream.avail_in));
    if (stream.total_in != input_read or stream.total_out != plain.items.len) return error.UnexpectedLibzSyncProgress;
    return .{
        .plain = try plain.toOwnedSlice(allocator),
        .marker_end_offset = marker_end_offset,
        .output_before_sync = output_before_sync,
        .input_read = input_read,
    };
}

fn encodeVortPartial(
    allocator: std.mem.Allocator,
    comptime wrapper: Wrapper,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) ![]u8 {
    return switch (wrapper) {
        .raw => encodeVortPartialWith(vort.RawDeflateIncrementalFixedEncoder, allocator, first, second, counts),
        .zlib => encodeVortPartialWith(vort.ZlibIncrementalFixedEncoder, allocator, first, second, counts),
        .gzip => encodeVortPartialWith(vort.GzipIncrementalFixedEncoder, allocator, first, second, counts),
    };
}

fn encodeVortPartialWith(
    comptime Encoder: type,
    allocator: std.mem.Allocator,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) ![]u8 {
    var encoder = Encoder.init(allocator);
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    try feedVort(&encoder, first, allocator, &wire, counts);
    encoder.partialFlush();
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > first.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        if (result.status == .need_input) break;
        if (result.status == .done or result.progress.output_written == 0)
            return error.NoProgress;
    }
    try feedVort(&encoder, second, allocator, &wire, counts);
    encoder.finish();
    iterations = 0;
    while (true) {
        iterations += 1;
        if (iterations > second.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        if (result.status == .done) break;
        if (result.progress.output_written == 0) return error.NoProgress;
    }
    return wire.toOwnedSlice(allocator);
}

fn deflateLibzPartial(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    first: []const u8,
    second: []const u8,
    counts: *Counts,
) ![]u8 {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2_(
        &stream,
        1,
        zlib.Z_DEFLATED,
        wrapper.windowBits(),
        8,
        zlib.Z_DEFAULT_STRATEGY,
        zlib.ZLIB_VERSION,
        @sizeOf(zlib.z_stream),
    ) != zlib.Z_OK) return error.ZlibFailure;
    defer _ = zlib.deflateEnd(&stream);
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    try feedLibz(&stream, first, allocator, &wire, counts);

    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > first.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        if (zlib.deflate(&stream, zlib.Z_PARTIAL_FLUSH) != zlib.Z_OK)
            return error.ZlibFailure;
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (stream.avail_out != 0) break;
        if (written == 0) return error.NoProgress;
    }
    try feedLibz(&stream, second, allocator, &wire, counts);
    iterations = 0;
    while (true) {
        iterations += 1;
        if (iterations > second.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.deflate(&stream, zlib.Z_FINISH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_STREAM_END) break;
        if (result != zlib.Z_OK or written == 0) return error.ZlibFailure;
    }
    return wire.toOwnedSlice(allocator);
}

fn fillPayload(payload: *[schedule.len * segment_len]u8) void {
    const phrase = "Vort deflateParams interoperability payload 0123456789\n";
    for (0..schedule.len) |segment_index| {
        const segment = payload[segment_index * segment_len ..][0..segment_len];
        var random: u32 = 0x9e37_79b9 ^ @as(u32, @intCast(segment_index *% 0x45d9_f3b));
        for (segment, 0..) |*byte, offset| {
            byte.* = if (offset < 768)
                phrase[(offset + segment_index * 7) % phrase.len]
            else if (offset < 1_280)
                @as(u8, 'A') + @as(u8, @intCast(segment_index % 7))
            else if (offset < 1_792)
                @as(u8, @intCast((offset / 17 + segment_index * 11) % 251))
            else
                randomByte(&random);
        }
    }
}

fn randomByte(state: *u32) u8 {
    state.* = state.* *% 1_664_525 +% 1_013_904_223;
    return @truncate(state.* >> 16);
}

fn encodeVort(
    allocator: std.mem.Allocator,
    comptime wrapper: Wrapper,
    payload: []const u8,
    counts: *Counts,
) ![]u8 {
    return switch (wrapper) {
        .raw => encodeVortWith(vort.RawDeflateIncrementalBestEncoder, allocator, wrapper, payload, counts),
        .zlib => encodeVortWith(vort.ZlibIncrementalBestEncoder, allocator, wrapper, payload, counts),
        .gzip => encodeVortWith(vort.GzipIncrementalBestEncoder, allocator, wrapper, payload, counts),
    };
}

fn encodeVortWith(
    comptime Encoder: type,
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    payload: []const u8,
    counts: *Counts,
) ![]u8 {
    var encoder = Encoder.init(allocator);
    defer encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);

    try requestVortParams(&encoder, schedule[0], allocator, &wire, counts);
    for (schedule, 0..) |params, index| {
        if (index != 0) {
            try requestVortParams(&encoder, params, allocator, &wire, counts);
            counts.params_changes += 1;
            if (isRequiredSameFamilyTransition(schedule[index - 1], params))
                counts.same_family_changes += 1;
        }
        const segment = payload[index * segment_len ..][0..segment_len];
        try feedVort(&encoder, segment, allocator, &wire, counts);
    }

    encoder.finish();
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > payload.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        if (result.status == .done) break;
        if (result.progress.output_written == 0) {
            std.log.err("vort finish made no progress wrapper={s}", .{wrapper.name()});
            return error.NoProgress;
        }
    }
    return try wire.toOwnedSlice(allocator);
}

fn requestVortParams(
    encoder: anytype,
    params: vort.DeflateParams,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
) !void {
    const before = encoder.snapshot();
    try encoder.requestParams(params);
    const requested = encoder.snapshot();
    const expected_boundary = if (before.active_params) |active|
        active.strategy != params.strategy or paramsFamily(active.level) != paramsFamily(params.level)
    else
        false;
    if (requested.params_boundary_pending != expected_boundary)
        return error.UnexpectedVortParamsBoundary;
    if (expected_boundary) counts.vort_boundary_requests += 1;
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > segment_len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step("", &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        const snapshot = encoder.snapshot();
        if (snapshot.requested_params == null and result.status == .need_input) {
            if (snapshot.active_params == null or !std.meta.eql(snapshot.active_params.?, params))
                return error.VortParamsNotApplied;
            if (snapshot.params_change_count != before.params_change_count + 1)
                return error.VortParamsChangeCountMismatch;
            counts.vort_observed_changes += 1;
            return;
        }
        if (result.progress.output_written == 0) return error.NoProgress;
    }
}

fn paramsFamily(level: u4) u2 {
    return if (level == 0) 0 else if (level <= 3) 1 else 2;
}

fn feedVort(
    encoder: anytype,
    input: []const u8,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
) !void {
    var offset: usize = 0;
    while (offset != input.len) {
        var tiny: [tiny_output_len]u8 = undefined;
        const result = try encoder.step(input[offset..], &tiny);
        counts.vort_tiny_steps += 1;
        try wire.appendSlice(allocator, tiny[0..result.progress.output_written]);
        offset += result.progress.input_read;
        if (result.status == .done) return error.EarlyStreamEnd;
        if (result.progress.input_read == 0 and result.progress.output_written == 0)
            return error.NoProgress;
    }
}

fn deflateLibz(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    payload: []const u8,
    counts: *Counts,
) ![]u8 {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2_(
        &stream,
        6,
        zlib.Z_DEFLATED,
        wrapper.windowBits(),
        8,
        zlib.Z_DEFAULT_STRATEGY,
        zlib.ZLIB_VERSION,
        @sizeOf(zlib.z_stream),
    ) != zlib.Z_OK) return error.ZlibFailure;
    defer _ = zlib.deflateEnd(&stream);

    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    for (schedule, 0..) |params, index| {
        if (index != 0) {
            try changeLibzParams(&stream, params, index == 1, allocator, &wire, counts);
            counts.params_changes += 1;
            if (isRequiredSameFamilyTransition(schedule[index - 1], params))
                counts.same_family_changes += 1;
        }
        const segment = payload[index * segment_len ..][0..segment_len];
        try feedLibz(&stream, segment, allocator, &wire, counts);
    }

    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > payload.len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.deflate(&stream, zlib.Z_FINISH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_STREAM_END) break;
        if (result != zlib.Z_OK) return error.ZlibFailure;
        if (written == 0) return error.NoProgress;
    }
    return try wire.toOwnedSlice(allocator);
}

fn changeLibzParams(
    stream: *zlib.z_stream,
    params: vort.DeflateParams,
    pressure_z_buf_error: bool,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
) !void {
    const level: c_int = @intCast(params.level);
    const strategy = zlibStrategy(params.strategy);
    if (pressure_z_buf_error) {
        var sentinel: u8 = undefined;
        stream.next_out = &sentinel;
        stream.avail_out = 0;
        const pressured = zlib.deflateParams(stream, level, strategy);
        counts.libz_tiny_calls += 1;
        if (pressured != zlib.Z_BUF_ERROR) return error.MissingZBufErrorPressure;
        counts.z_buf_errors += 1;
    }

    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > segment_len * 8) return error.NoProgress;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.deflateParams(stream, level, strategy);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_OK) return;
        if (result != zlib.Z_BUF_ERROR) return error.ZlibFailure;
        counts.z_buf_errors += 1;
        if (written == 0) return error.NoProgress;
    }
}

fn feedLibz(
    stream: *zlib.z_stream,
    input: []const u8,
    allocator: std.mem.Allocator,
    wire: *std.ArrayList(u8),
    counts: *Counts,
) !void {
    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);
    while (stream.avail_in != 0) {
        const before_input = stream.avail_in;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        if (zlib.deflate(stream, zlib.Z_NO_FLUSH) != zlib.Z_OK)
            return error.ZlibFailure;
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try wire.appendSlice(allocator, tiny[0..written]);
        if (before_input == stream.avail_in and written == 0) return error.NoProgress;
    }
}

fn inflateLibz(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    wire: []const u8,
    counts: *Counts,
) ![]u8 {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.inflateInit2_(
        &stream,
        wrapper.windowBits(),
        zlib.ZLIB_VERSION,
        @sizeOf(zlib.z_stream),
    ) != zlib.Z_OK) return error.ZlibFailure;
    defer _ = zlib.inflateEnd(&stream);

    stream.next_in = @constCast(wire.ptr);
    stream.avail_in = @intCast(wire.len);
    var plain: std.ArrayList(u8) = .empty;
    errdefer plain.deinit(allocator);
    var iterations: usize = 0;
    while (true) {
        iterations += 1;
        if (iterations > schedule.len * segment_len * 8) return error.NoProgress;
        const before_input = stream.avail_in;
        var tiny: [tiny_output_len]u8 = undefined;
        stream.next_out = &tiny;
        stream.avail_out = tiny.len;
        const result = zlib.inflate(&stream, zlib.Z_NO_FLUSH);
        counts.libz_tiny_calls += 1;
        const written = tiny.len - @as(usize, @intCast(stream.avail_out));
        try plain.appendSlice(allocator, tiny[0..written]);
        if (result == zlib.Z_STREAM_END) break;
        if (result != zlib.Z_OK and result != zlib.Z_BUF_ERROR)
            return error.ZlibFailure;
        if (before_input == stream.avail_in and written == 0) return error.NoProgress;
    }
    if (stream.avail_in != 0) return error.TrailingCompressedData;
    return try plain.toOwnedSlice(allocator);
}

fn decodeVort(
    allocator: std.mem.Allocator,
    wrapper: Wrapper,
    wire: []const u8,
    expected_len: usize,
) ![]u8 {
    return switch (wrapper) {
        .raw => vort.decodeRawDeflateAllocExactSize(allocator, wire, expected_len),
        .zlib => vort.decodeZlibAllocExactSize(allocator, wire, expected_len),
        .gzip => vort.decodeGzipAllocExactSize(allocator, wire, expected_len),
    };
}

fn zlibStrategy(strategy: vort.DeflateParams.Strategy) c_int {
    return switch (strategy) {
        .default => zlib.Z_DEFAULT_STRATEGY,
        .filtered => zlib.Z_FILTERED,
        .huffman_only => zlib.Z_HUFFMAN_ONLY,
        .rle => zlib.Z_RLE,
        .fixed => zlib.Z_FIXED,
    };
}

fn isRequiredSameFamilyTransition(before: vort.DeflateParams, after: vort.DeflateParams) bool {
    if (before.strategy != .default or after.strategy != .default) return false;
    return (before.level == 1 and after.level == 3) or
        (before.level == 3 and after.level == 1) or
        (before.level == 4 and after.level == 9) or
        (before.level == 9 and after.level == 4);
}

fn expectEqual(wrapper: Wrapper, direction: []const u8, expected: []const u8, actual: []const u8) !void {
    if (!std.mem.eql(u8, expected, actual)) {
        std.log.err(
            "deflate params mismatch wrapper={s} direction={s} expected={d} actual={d}",
            .{ wrapper.name(), direction, expected.len, actual.len },
        );
        return error.DecodeMismatch;
    }
}
