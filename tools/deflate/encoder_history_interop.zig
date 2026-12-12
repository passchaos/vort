//! Compare incremental encoder history exports with zlib's deflateGetDictionary.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const RawEncoder = codec.RawDeflateIncrementalBestEncoder;

const max_window = 32 * 1024;
const preset_overflow = 97;
const prefix_len = 101;
const regrowth_len = 43;
const continuation_len = 1024;
const output_chunk = 4096;
const max_pump_calls = 2 * max_window / output_chunk + 8;
const max_zlib_history_gap = 258;

const Row = struct {
    wrapper: reference.Wrapper,
    window_bits: u5 = 15,
    preset: bool = false,
};
const rows = [_]Row{
    .{ .wrapper = .raw, .preset = true },
    .{ .wrapper = .raw },
    .{ .wrapper = .zlib, .window_bits = 9, .preset = true },
    .{ .wrapper = .gzip },
};
const Evidence = struct { exact: usize = 0, overlap: usize = 0 };
const Checkpoint = enum { initial, prefix_accepted, sync_flushed, window_edge, window_edge_flushed, full_flushed, history_regrown };

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var fixture: [2 * max_window + preset_overflow + regrowth_len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x96be1ac54d770f83);
    prng.random().bytes(&fixture);
    var evidence: Evidence = .{};
    inline for (rows) |row| {
        checkRow(row, allocator, &fixture, &evidence) catch |err| {
            std.log.err("wrapper={s} window_bits={d} preset={any}", .{ @tagName(row.wrapper), row.window_bits, row.preset });
            return err;
        };
    }
    try out.print(
        "deflate_encoder_history_interop_ok zlib={s} rows={d} exact={d} overlap={d} preset_cross_decodes=1\n",
        .{ std.mem.span(C.zlibVersion()), rows.len, evidence.exact, evidence.overlap },
    );
}

fn checkRow(comptime row: Row, allocator: std.mem.Allocator, fixture: []const u8, evidence: *Evidence) !void {
    const window = @as(usize, 1) << row.window_bits;
    const preset_len = if (row.preset) window + preset_overflow else 0;
    const dictionary = fixture[0..preset_len];
    // Give both encoders enough history to slide near the window edge. zlib
    // truncates the oversized preset before counting input towards that edge.
    const bulk_end = 2 * window - 37 - if (row.preset) window else 0;
    const plain = fixture[preset_len..][0 .. bulk_end + regrowth_len];
    const window_bits: c_int = switch (row.wrapper) {
        .raw => -@as(c_int, row.window_bits),
        .zlib => row.window_bits,
        .gzip => @as(c_int, row.window_bits) + 16,
    };
    var libz: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.deflateInit2_(&libz, 6, C.Z_DEFLATED, window_bits, 8, C.Z_DEFAULT_STRATEGY, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzDeflateInit;
    defer _ = C.deflateEnd(&libz);
    if (row.preset and C.deflateSetDictionary(&libz, dictionary.ptr, @intCast(dictionary.len)) != C.Z_OK)
        return error.LibzDeflateDictionary;

    const raw_options: RawEncoder.Options = .{
        .block_len = @min(window / 2, 1024),
        .compression = codec.optionsForLevel(.default),
    };
    var encoder = switch (row.wrapper) {
        .raw => if (row.preset) RawEncoder.initWithDictionary(allocator, raw_options, dictionary) else RawEncoder.initWithOptions(allocator, raw_options),
        .zlib => codec.ZlibIncrementalBestEncoder.initWithDictionary(allocator, .{ .raw = raw_options, .window_bits = row.window_bits }, dictionary),
        .gzip => codec.GzipIncrementalBestEncoder.initWithOptions(allocator, .{ .raw = raw_options }),
    };
    defer encoder.deinit();

    try checkHistory(&encoder, &libz, dictionary, window, .initial, evidence);
    try feedVort(&encoder, plain[0..prefix_len]);
    try pumpReference(&libz, plain[0..prefix_len], C.Z_NO_FLUSH);
    const first = fixture[0 .. preset_len + prefix_len];
    try checkHistory(&encoder, &libz, first, window, .prefix_accepted, evidence);
    encoder.flush();
    try drainVort(&encoder);
    try pumpReference(&libz, "", C.Z_SYNC_FLUSH);
    try checkHistory(&encoder, &libz, first, window, .sync_flushed, evidence);

    try feedVort(&encoder, plain[prefix_len..bulk_end]);
    try pumpReference(&libz, plain[prefix_len..bulk_end], C.Z_NO_FLUSH);
    const at_edge = fixture[0 .. preset_len + bulk_end];
    try checkHistory(&encoder, &libz, at_edge, window, .window_edge, evidence);
    if (row.wrapper == .raw and row.preset) {
        var vort_storage: [max_window]u8 = undefined;
        var libz_storage: [max_window]u8 = undefined;
        const exported = try encoder.copyHistory(&vort_storage);
        const libz_dictionary = try libzDictionary(&libz, &libz_storage);
        try crossDecodePreset(allocator, exported, libz_dictionary, tail(at_edge, continuation_len));
    }

    encoder.blockFlush();
    try drainVort(&encoder);
    try pumpReference(&libz, "", C.Z_BLOCK);
    try checkHistory(&encoder, &libz, at_edge, window, .window_edge_flushed, evidence);

    encoder.fullFlush();
    try drainVort(&encoder);
    try pumpReference(&libz, "", C.Z_FULL_FLUSH);
    try checkHistory(&encoder, &libz, "", window, .full_flushed, evidence);
    try feedVort(&encoder, plain[bulk_end..]);
    try pumpReference(&libz, plain[bulk_end..], C.Z_NO_FLUSH);
    try checkHistory(&encoder, &libz, plain[bulk_end..], window, .history_regrown, evidence);
}

fn checkHistory(encoder: anytype, libz: *C.z_stream, accepted: []const u8, window: usize, checkpoint: Checkpoint, evidence: *Evidence) !void {
    const expected = tail(accepted, window);
    var vort_storage: [max_window]u8 = undefined;
    const vort = try encoder.copyHistory(&vort_storage);
    const vort_len = encoder.retainedHistoryLen();
    if (vort_len != expected.len or !std.mem.eql(u8, vort, expected)) {
        std.log.err("checkpoint={s} expected_len={d} vort_len={d} copied_len={d}", .{ @tagName(checkpoint), expected.len, vort_len, vort.len });
        return error.VortEncoderHistory;
    }

    var libz_storage: [max_window]u8 = undefined;
    const upstream = try libzDictionary(libz, &libz_storage);
    // zlib documents up to 258 bytes lost to lookahead near a window slide.
    // The whole Vort export was checked above, so check all of zlib's overlap.
    const min_len = switch (checkpoint) {
        .window_edge, .window_edge_flushed => expected.len - max_zlib_history_gap,
        else => expected.len,
    };
    if (upstream.len < min_len or upstream.len > expected.len or
        !std.mem.eql(u8, upstream, tail(vort, upstream.len)))
    {
        std.log.err("checkpoint={s} expected_len={d} libz_len={d}", .{ @tagName(checkpoint), expected.len, upstream.len });
        return error.LibzEncoderHistory;
    }
    if (upstream.len == expected.len) {
        evidence.exact += 1;
    } else {
        evidence.overlap += 1;
    }
}

fn libzDictionary(libz: *C.z_stream, output: *[max_window]u8) ![]const u8 {
    var len: c_uint = 0;
    if (C.deflateGetDictionary(libz, output, &len) != C.Z_OK or len > output.len)
        return error.LibzGetDictionary;
    return output[0..len];
}

fn tail(bytes: []const u8, limit: usize) []const u8 {
    return bytes[bytes.len -| limit..];
}

fn feedVort(encoder: anytype, input: []const u8) !void {
    var pending = input;
    for (0..max_pump_calls) |_| {
        var output: [output_chunk]u8 = undefined;
        const result = try encoder.step(pending, &output);
        if (result.status == .done or result.progress.input_read > pending.len)
            return error.VortDeflateProgress;
        pending = pending[result.progress.input_read..];
        if (pending.len == 0) return;
        if (result.progress.input_read == 0 and result.progress.output_written == 0)
            return error.VortDeflateNoProgress;
    }
    return error.VortDeflateNoProgress;
}

fn drainVort(encoder: anytype) !void {
    for (0..max_pump_calls) |_| {
        var output: [output_chunk]u8 = undefined;
        const result = try encoder.step("", &output);
        if (result.status == .need_input) return;
        if (result.status != .need_output or result.progress.output_written == 0)
            return error.VortDeflateProgress;
    }
    return error.VortDeflateNoProgress;
}

fn pumpReference(libz: *C.z_stream, input: []const u8, flush: c_int) !void {
    libz.next_in = @constCast(input.ptr);
    libz.avail_in = @intCast(input.len);
    for (0..max_pump_calls) |_| {
        const before = libz.avail_in;
        var output: [output_chunk]u8 = undefined;
        libz.next_out = &output;
        libz.avail_out = output.len;
        if (C.deflate(libz, flush) != C.Z_OK) return error.LibzDeflate;
        if (libz.avail_in == 0 and (flush == C.Z_NO_FLUSH or libz.avail_out != 0)) return;
        if (libz.avail_in == before and libz.avail_out == output.len) return error.LibzDeflateNoProgress;
    }
    return error.LibzDeflateNoProgress;
}

fn crossDecodePreset(allocator: std.mem.Allocator, exported: []const u8, libz_dictionary: []const u8, plain: []const u8) !void {
    var encoder = RawEncoder.initExactSizeWithDictionary(allocator, .{ .compression = codec.optionsForLevel(.default) }, plain.len, exported);
    defer encoder.deinit();
    var compressed: [continuation_len + 64]u8 = undefined;
    const accepted = try encoder.step(plain, &compressed);
    if (accepted.status != .need_input or accepted.progress.input_read != plain.len)
        return error.VortPresetEncode;
    const written = accepted.progress.output_written;
    encoder.finish();
    const finished = try encoder.step("", compressed[written..]);
    if (finished.status != .done) return error.VortPresetEncode;
    const wire = compressed[0 .. written + finished.progress.output_written];
    if (try reference.inflate(.raw, wire) != .data)
        return error.LibzAcceptedRawWithoutPreset;

    var libz: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&libz, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&libz);
    if (C.inflateSetDictionary(&libz, libz_dictionary.ptr, @intCast(libz_dictionary.len)) != C.Z_OK)
        return error.LibzInflateDictionary;
    var decoded: [continuation_len + 1]u8 = undefined;
    libz.next_in = @constCast(wire.ptr);
    libz.avail_in = @intCast(wire.len);
    libz.next_out = &decoded;
    libz.avail_out = decoded.len;
    if (C.inflate(&libz, C.Z_FINISH) != C.Z_STREAM_END or libz.avail_in != 0 or
        libz.total_out != plain.len or !std.mem.eql(u8, decoded[0..plain.len], plain))
        return error.LibzPresetDecode;
}
