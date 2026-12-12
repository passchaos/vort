//! Replay long zlib presets with verified callback publication.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Sha256 = std.crypto.hash.sha2.Sha256;

const dictionary_len = 64 * 1024;
const first_distance = 32_500;
const compact_len = 651;
const ring_len = 65_057;
const header_len = 6;
const footer_len = 4;
const max_wire_len = 2048;

const Preset = struct {
    bytes: *const [dictionary_len]u8,
    id: u32,
};

const Fixture = struct {
    wire: []const u8,
    plain: []const u8,
};

const Scenario = enum { complete, truncated, corrupt, trailing };
const Counts = struct {
    complete: usize = 0,
    truncated: usize = 0,
    corrupt: usize = 0,
    trailing: usize = 0,
    dictionary_retries: usize = 0,
    io_retries: usize = 0,
    concatenated_restores: usize = 0,
};

pub fn verifyIfRequested(comptime Harness: type, allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    const enabled = std.c.getenv("VORT_DEFLATE_SOURCE_PRESET") orelse return;
    if (!std.mem.eql(u8, std.mem.span(enabled), "1")) return;

    var dictionary: [dictionary_len]u8 = undefined;
    std.crypto.hash.sha3.Shake256.hash("Vort long wrapped Deflate dictionary audit v1", &dictionary, .{});
    const preset: Preset = .{ .bytes = &dictionary, .id = reference.adler(&dictionary) };
    const old_segment = dictionary[dictionary.len - first_distance ..];
    const compact = old_segment[0..compact_len];
    var ring: [ring_len]u8 = undefined;
    for (&ring, 0..) |*byte, i| byte.* = old_segment[i % old_segment.len];

    const compact_wire = try reference.deflate(allocator, .zlib, compact, &dictionary);
    defer allocator.free(compact_wire);
    const ring_wire = try reference.deflate(allocator, .zlib, &ring, &dictionary);
    defer allocator.free(ring_wire);
    const first: Fixture = .{ .wire = compact_wire, .plain = compact };
    const fixtures = [_]Fixture{ first, .{ .wire = ring_wire, .plain = &ring } };
    var digest = Sha256.init(.{});
    digest.update(&dictionary);
    var counts: Counts = .{};
    for (fixtures) |fixture| {
        errdefer std.log.err("zlib preset fixture plain={d} wire={d}", .{ fixture.plain.len, fixture.wire.len });
        try verifyReferenceDistance(allocator, fixture, preset);
        try verifyFixture(Harness, allocator, fixture, first, preset, &counts);
        var wire_digest: [Sha256.digest_length]u8 = undefined;
        Sha256.hash(fixture.wire, &wire_digest, .{});
        digest.update(&wire_digest);
    }

    const modes = 2 * Harness.schedules.len;
    const slices = compact_wire.len + ring_wire.len;
    if (counts.complete != modes * fixtures.len or counts.truncated != modes * (slices - fixtures.len) or
        counts.corrupt != counts.complete or counts.trailing != counts.complete or counts.io_retries != counts.complete or
        counts.dictionary_retries != modes * (slices + fixtures.len) or counts.concatenated_restores != counts.complete)
        return error.MissingDeflatePresetCoverage;
    try out.print(
        "deflate_source_preset_interop_ok zlib={s} dictionary_bytes={d} dictionary_id={x:0>8} history_distance={d} " ++
            "fixtures={d} compact_wire_bytes={d} ring_wire_bytes={d} accepted={d} truncated={d} bad_adler={d} " ++
            "strict_suffix={d} dictionary_retries={d} io_retries={d} concatenation_cut_restores={d} corpus_sha256={s}\n",
        .{
            std.mem.span(C.zlibVersion()), dictionary.len,            preset.id,         first_distance,               fixtures.len,
            compact_wire.len,              ring_wire.len,             counts.complete,   counts.truncated,             counts.corrupt,
            counts.trailing,               counts.dictionary_retries, counts.io_retries, counts.concatenated_restores, std.fmt.bytesToHex(digest.finalResult(), .lower),
        },
    );
}

fn verifyReferenceDistance(allocator: std.mem.Allocator, fixture: Fixture, preset: Preset) !void {
    const wire = fixture.wire;
    if (wire.len <= header_len + footer_len or wire.len > max_wire_len or wire[0] >> 4 != 7 or
        wire[1] & 0x20 == 0 or std.mem.readInt(u32, wire[2..header_len], .big) != preset.id)
        return error.MissingLibzPresetHeader;
    const payload = wire[header_len .. wire.len - footer_len];
    const output = try allocator.alloc(u8, fixture.plain.len + 1);
    defer allocator.free(output);
    for ([_]usize{ first_distance, first_distance - 1 }) |history_len| {
        var z = std.mem.zeroes(C.z_stream);
        if (C.inflateInit2_(&z, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
            return error.LibzPresetRawInit;
        defer _ = C.inflateEnd(&z);
        const tail = preset.bytes[dictionary_len - history_len ..];
        if (C.inflateSetDictionary(&z, tail.ptr, @intCast(tail.len)) != C.Z_OK)
            return error.LibzPresetRawDictionary;
        z.next_in = @constCast(payload.ptr);
        z.avail_in = @intCast(payload.len);
        z.next_out = output.ptr;
        z.avail_out = @intCast(output.len);
        const status = C.inflate(&z, C.Z_FINISH);
        if (history_len == first_distance) {
            if (status != C.Z_STREAM_END or z.avail_in != 0 or z.total_out != fixture.plain.len or
                !std.mem.eql(u8, output[0..fixture.plain.len], fixture.plain))
                return error.LibzPresetDistanceWitness;
        } else if (status != C.Z_DATA_ERROR or z.total_out != 0 or z.msg == null or
            std.mem.indexOf(u8, std.mem.span(z.msg), "distance") == null)
        {
            // Losing one history byte must invalidate the first decoded match.
            return error.LibzPresetDistanceWitness;
        }
    }
}

fn verifyFixture(comptime H: type, allocator: std.mem.Allocator, fixture: Fixture, first: Fixture, preset: Preset, counts: *Counts) !void {
    const stage = try allocator.alloc(u8, fixture.plain.len);
    defer allocator.free(stage);
    const corrupt = try allocator.dupe(u8, fixture.wire);
    defer allocator.free(corrupt);
    corrupt[corrupt.len - 1] ^= 1;
    const with_suffix = try std.mem.concat(allocator, u8, &.{ fixture.wire, "\xfa" });
    defer allocator.free(with_suffix);
    const paired_wire = try std.mem.concat(allocator, u8, &.{ first.wire, fixture.wire[0 .. fixture.wire.len - 1] });
    defer allocator.free(paired_wire);
    const paired_plain = try std.mem.concat(allocator, u8, &.{ first.plain, fixture.plain });
    defer allocator.free(paired_plain);

    for (H.schedules) |schedule| {
        inline for (.{ false, true }) |auto_detect| {
            errdefer std.log.err("zlib preset replay auto={} read={d} write={d}", .{
                auto_detect, schedule.read_chunk, schedule.write_chunk,
            });
            const Decoder = if (auto_detect) codec.ZlibOrGzipVerifiedSourceDecoder else codec.ZlibVerifiedSourceDecoder;
            const bits = if (auto_detect) H.detect_window_bits else reference.bits(.zlib);
            try checkSlice(H, Decoder, bits, fixture.wire, fixture.plain, preset, schedule, .complete, stage, counts);
            for (1..fixture.wire.len) |cut| {
                try checkSlice(H, Decoder, bits, fixture.wire[0..cut], fixture.plain, preset, schedule, .truncated, stage, counts);
            }
            try checkSlice(H, Decoder, bits, corrupt, fixture.plain, preset, schedule, .corrupt, stage, counts);
            try checkSlice(H, Decoder, bits, with_suffix, fixture.plain, preset, schedule, .trailing, stage, counts);
            try checkIoRetry(H, Decoder, fixture, preset, schedule, stage, counts);
            try checkConcatenatedCut(H, Decoder, .{ .wire = paired_wire, .plain = paired_plain }, first, preset, schedule, stage, counts);
        }
    }
}

fn options(comptime H: type, comptime Decoder: type, fixture: Fixture, concatenated: bool) Decoder.Options {
    return .{
        .input_offset = H.source_offset,
        .input_len = fixture.wire.len,
        .output_offset = H.sink_offset,
        .decode = .{ .allow_concatenated = concatenated, .allow_trailing_data = false, .max_output_len = fixture.plain.len },
    };
}

fn resumeDictionary(comptime H: type, decoder: anytype, input: *H.InputState, output: *H.OutputState, preset: Preset, at: usize, counts: *Counts) !void {
    const source = input.source();
    const sink = output.sink();
    const previous_writes = output.write_calls;
    try H.expectVortError(error.NeedDictionary, decoder.pump(source, sink));
    const paused = decoder.snapshot();
    const checkpoint = decoder.checkpoint();
    if (decoder.requiredDictionaryId() != preset.id or paused.input_read != at or output.write_calls != previous_writes or
        paused.decoded_output != output.written or paused.output_written != output.written or
        paused.complete_output_written != output.written or paused.staged_output != 0 or paused.pending_output != 0)
        return error.VortPresetDictionaryProgress;
    const reads = input.read_calls;
    const writes = output.write_calls;
    try H.expectVortError(error.DictionaryMismatch, decoder.provideDictionary(preset.bytes[1..]));
    var offered = preset.bytes.*;
    offered[0] ^= 1;
    try H.expectVortError(error.DictionaryMismatch, decoder.provideDictionary(&offered));
    try H.expectVortError(error.NeedDictionary, decoder.pump(source, sink));
    if (!std.meta.eql(paused, decoder.snapshot()) or !std.meta.eql(checkpoint, decoder.checkpoint()) or
        input.read_calls != reads or output.write_calls != writes or decoder.requiredDictionaryId() != preset.id)
        return error.VortPresetDictionaryRefusalProgress;
    offered[0] ^= 1;
    try decoder.provideDictionary(&offered);
    @memset(&offered, 0xa5);
    if (decoder.requiredDictionaryId() != null or !std.meta.eql(paused, decoder.snapshot()))
        return error.VortPresetDictionaryResumeProgress;
    counts.dictionary_retries += 1;
}

fn checkSlice(comptime H: type, comptime Decoder: type, bits: c_int, wire: []const u8, plain: []const u8, preset: Preset, schedule: anytype, scenario: Scenario, stage: []u8, counts: *Counts) !void {
    errdefer std.log.err("zlib preset slice={s} bytes={d}", .{ @tagName(scenario), wire.len });
    const reply = try H.inflate(bits, wire, plain, preset.bytes, schedule, null);
    const expected: @TypeOf(reply.verdict) = switch (scenario) {
        .complete, .trailing => .complete,
        .corrupt => .corrupt,
        .truncated => .truncated,
    };
    const member_len = wire.len - @intFromBool(scenario == .trailing);
    const request: ?usize = if (wire.len >= header_len) header_len else null;
    if (reply.input_read != member_len or reply.verdict != expected or reply.dictionary_request_offset != request or
        (scenario != .truncated and reply.output_written != plain.len))
        return error.LibzPresetReplayMismatch;

    var history: [H.history_len]u8 = undefined;
    var input_scratch: [127]u8 = undefined;
    var input: H.InputState = .{ .bytes = wire, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: H.OutputState = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var opts = options(H, Decoder, .{ .wire = wire, .plain = plain }, false);
    if (scenario == .complete) opts.decode.expected_output_len = plain.len;
    var decoder = try Decoder.init(opts, &history, &input_scratch, stage);
    if (request) |at| {
        try resumeDictionary(H, &decoder, &input, &output, preset, at, counts);
        if ((input.delivered > at) != (wire.len > at and schedule.read_chunk > 1))
            return error.VortPresetDictionaryLookahead;
    }

    const result = decoder.pump(input.source(), output.sink());
    if (scenario == .complete) {
        try H.expectCompletion(try result, &output, .{ .input_read = member_len, .output_written = plain.len });
        const state = decoder.snapshot();
        if (!state.done or state.complete_output_written != plain.len) return error.VortPresetCompletion;
        if (Decoder == codec.ZlibOrGzipVerifiedSourceDecoder and decoder.decodeSnapshot().format != .zlib)
            return error.VortPresetDetectedFormat;
        counts.complete += 1;
        return;
    }

    const expected_error: anyerror = switch (scenario) {
        .truncated => error.TruncatedFrame,
        .corrupt => error.ChecksumMismatch,
        .trailing => error.TrailingData,
        .complete => unreachable,
    };
    try H.expectVortError(expected_error, result);
    const state = decoder.snapshot();
    const reads = input.read_calls;
    try H.expectVortError(expected_error, decoder.pump(input.source(), output.sink()));
    if (state.done or output.write_calls != 0 or state.output_written != 0 or state.complete_output_written != 0 or
        state.pending_output != 0 or input.read_calls != reads or decoder.checkpoint() != null or
        !std.meta.eql(state, decoder.snapshot()) or
        (scenario != .trailing and (state.input_read != reply.input_read or input.delivered != member_len)))
        return error.VortPresetUnverifiedOutput;
    switch (scenario) {
        .truncated => counts.truncated += 1,
        .corrupt => counts.corrupt += 1,
        .trailing => counts.trailing += 1,
        .complete => unreachable,
    }
}

fn checkIoRetry(comptime H: type, comptime Decoder: type, fixture: Fixture, preset: Preset, schedule: anytype, stage: []u8, counts: *Counts) !void {
    var history: [H.history_len]u8 = undefined;
    var input_scratch: [127]u8 = undefined;
    var small_stage: [257]u8 = undefined;
    var input: H.InputState = .{ .bytes = fixture.wire, .chunk_size = schedule.read_chunk, .fail_at = fixture.wire.len - 1 };
    var output: H.OutputState = .{ .expected = fixture.plain, .chunk_size = schedule.write_chunk, .fail_at = 31 };
    var decoder = try Decoder.init(options(H, Decoder, fixture, false), &history, &input_scratch, &small_stage);
    try resumeDictionary(H, &decoder, &input, &output, preset, header_len, counts);
    try H.expectVortError(error.OutputTooSmall, decoder.pump(input.source(), output.sink()));
    if ((decoder.snapshot().required_member_scratch_len orelse 0) <= small_stage.len or output.write_calls != 0)
        return error.VortPresetStageHint;
    try decoder.replaceMemberScratch(stage);
    @memset(&small_stage, 0xa5);

    try H.expectVortError(error.SourceReadFailed, decoder.pump(input.source(), output.sink()));
    const at_footer = decoder.snapshot();
    if (input.failures != 1 or at_footer.input_read != fixture.wire.len - 1 or
        at_footer.staged_output != fixture.plain.len or output.write_calls != 0)
        return error.VortPresetReadRetryProgress;
    input.fail_at = null;
    try H.expectVortError(error.SinkWriteFailed, decoder.pump(input.source(), output.sink()));
    const publishing = decoder.snapshot();
    if (output.failures != 1 or publishing.input_read != fixture.wire.len or publishing.complete_output_written != 0 or
        publishing.output_written != output.fail_at.? or publishing.pending_output != fixture.plain.len - output.written)
        return error.VortPresetWriteRetryProgress;
    const reads = input.read_calls;
    output.fail_at = null;
    try H.expectCompletion(try decoder.pump(input.source(), output.sink()), &output, .{
        .input_read = fixture.wire.len,
        .output_written = fixture.plain.len,
    });
    if (input.read_calls != reads) return error.VortPresetRetryReadAhead;
    counts.io_retries += 1;
}

fn checkConcatenatedCut(comptime H: type, comptime Decoder: type, paired: Fixture, first: Fixture, preset: Preset, schedule: anytype, stage: []u8, counts: *Counts) !void {
    var history: [H.history_len]u8 = undefined;
    var input_scratch: [127]u8 = undefined;
    var input: H.InputState = .{ .bytes = paired.wire, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: H.OutputState = .{ .expected = paired.plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var opts = options(H, Decoder, paired, true);
    var decoder = try Decoder.init(opts, &history, &input_scratch, stage);
    var first_checkpoint: Decoder.MemberCheckpoint = undefined;
    first_checkpoint.input_read = first.wire.len;
    first_checkpoint.output_written = first.plain.len;
    first_checkpoint.member_count = 1;
    first_checkpoint.member_offset = 0;
    first_checkpoint.member_output = first.plain.len;
    if (@hasField(Decoder.MemberCheckpoint, "format")) first_checkpoint.format = .zlib;
    try resumeDictionary(H, &decoder, &input, &output, preset, header_len, counts);
    try H.expectVerifiedBoundary(&decoder, &input, &output, first_checkpoint);

    const writes = output.write_calls;
    for ([_]bool{ false, true }) |restore| {
        if (restore) {
            opts.checkpoint = first_checkpoint;
            input.delivered = first.wire.len;
            decoder = try Decoder.init(opts, &history, &input_scratch, stage);
        }
        try resumeDictionary(H, &decoder, &input, &output, preset, first.wire.len + header_len, counts);
        try H.expectVortError(error.TruncatedFrame, decoder.pump(input.source(), output.sink()));
        const cut = decoder.snapshot();
        if (cut.input_read != paired.wire.len or cut.pending_output != 0 or cut.complete_output_written != first.plain.len or
            cut.output_written != first.plain.len or output.written != first.plain.len or output.write_calls != writes or
            !std.meta.eql(decoder.checkpoint(), @as(?Decoder.MemberCheckpoint, first_checkpoint)))
            return error.VortPresetConcatenatedCutProgress;
    }
    counts.concatenated_restores += 1;
}
