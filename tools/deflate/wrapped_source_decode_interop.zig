//! Compare short-buffer wrapper decoding with libz in both wire directions.
const std = @import("std");
const codec = @import("codec");
const reference = @import("incremental_relaxed/reference.zig");
const upstream_corpus = @import("source_decode_corpus.zig");
const C = reference.C;
const Wrapper = reference.Wrapper;
const Zlib = codec.ZlibSourceDecoder;
const ZlibVerified = codec.ZlibVerifiedSourceDecoder;
const Gzip = codec.GzipSourceDecoder;
const Auto = codec.ZlibOrGzipSourceDecoder;
const AutoVerified = codec.ZlibOrGzipVerifiedSourceDecoder;
const AutoIncremental = codec.ZlibOrGzipIncrementalDecoder;
const AutoCheckpoint = AutoIncremental.DetectedMemberCheckpoint;
const MemberCheckpoint = Gzip.MemberCheckpoint;
const HeaderEvent = codec.GzipIncrementalDecoder.HeaderEvent;
const Source = @typeInfo(@TypeOf(Gzip.pump)).@"fn".params[1].type.?;
const Sink = @typeInfo(@TypeOf(Gzip.pump)).@"fn".params[2].type.?;

const window_len = 32 * 1024;
const large_len = 2 * window_len + 257;
const input_offset: u64 = (1 << 32) + 17;
const output_offset: u64 = (1 << 33) + 19;
const source_max = 97;
const sink_max = 79;
const auto_window_bits: c_int = 47;
const suffix = "unconsumed zlib/gzip suffix beyond the validated footer";

const Schedule = struct { read_chunk: usize, write_chunk: usize };
const tiny: Schedule = .{ .read_chunk = 1, .write_chunk = 1 };
const uneven: Schedule = .{ .read_chunk = 23, .write_chunk = 17 };

const Counts = struct {
    libz_members: usize = 0,
    vort_streams: usize = 0,
    large_streams: usize = 0,
    libz_suffixes: usize = 0,
    vort_suffixes: usize = 0,
    short_reads: usize = 0,
    short_writes: usize = 0,
    concatenated: usize = 0,
    dictionary_requests: usize = 0,
    footer_failures: usize = 0,
    source_retries: usize = 0,
    sink_retries: usize = 0,
    zlib_checkpoint_cases: usize = 0,
    zlib_verified_cases: usize = 0,
    gzip_checkpoint_cases: usize = 0,
    gzip_verified_cases: usize = 0,
    fixed_format_restore_cases: usize = 0,
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    try @import("source_encode_interop.zig").verify(allocator, out);
    try @import("source_params_interop.zig").verify(allocator, out);
    const plain = try allocator.alloc(u8, large_len + 71);
    defer allocator.free(plain);
    const pattern = "source-backed DEFLATE over short wrapper reads\n";
    for (plain, 0..) |*byte, i| byte.* = if (i % 4093 == 0) @truncate(i / 3) else pattern[i % pattern.len];

    var counts: Counts = .{};
    var auto_counts: Counts = .{};
    try checkWrapper(.zlib, allocator, plain, &counts, &auto_counts);
    try checkWrapper(.gzip, allocator, plain, &counts, &auto_counts);
    try checkDictionary(allocator, &counts, &auto_counts);
    if (counts.libz_suffixes == 0 or counts.vort_suffixes == 0 or
        counts.short_reads == 0 or counts.short_writes == 0 or counts.large_streams == 0 or
        counts.concatenated != 2 or counts.dictionary_requests != 1 or counts.footer_failures != 5 or
        counts.source_retries != 2 or counts.sink_retries != 2 or
        counts.zlib_checkpoint_cases != 2 or counts.zlib_verified_cases != 4 or
        counts.gzip_checkpoint_cases != 4 or counts.gzip_verified_cases != 3)
        return error.MissingWrappedSourceDecodeCoverage;
    if (auto_counts.libz_members != 11 or auto_counts.vort_streams != 11 or
        auto_counts.libz_suffixes == 0 or auto_counts.vort_suffixes == 0 or
        auto_counts.dictionary_requests != 1 or auto_counts.source_retries != 2 or auto_counts.sink_retries != 2 or
        auto_counts.zlib_checkpoint_cases != 2 or auto_counts.gzip_checkpoint_cases != 2 or auto_counts.fixed_format_restore_cases != 2 or
        auto_counts.zlib_verified_cases != 1 or auto_counts.gzip_verified_cases != 1 or auto_counts.footer_failures != 2)
        return error.MissingAutoWrappedSourceDecodeCoverage;

    try out.print(
        "deflate_wrapped_source_decode_interop_ok zlib={s} libz_members={d} vort_streams={d} " ++
            "large_streams={d} libz_suffixes={d} vort_suffixes={d} short_reads={d} short_writes={d} " ++
            "concatenated={d} dictionary_requests={d} footer_failures={d} source_retries={d} sink_retries={d} " ++
            "auto_libz_members={d} auto_vort_streams={d} auto_libz_suffixes={d} auto_vort_suffixes={d} " ++
            "auto_dictionary_requests={d} auto_source_retries={d} auto_sink_retries={d} " ++
            "gzip_checkpoint_cases={d} gzip_verified_cases={d} zlib_checkpoint_cases={d} zlib_verified_cases={d} " ++
            "auto_detected_zlib_checkpoint_cases={d} auto_detected_gzip_checkpoint_cases={d} auto_fixed_format_restore_cases={d} " ++
            "auto_verified_zlib_cases={d} auto_verified_gzip_cases={d} auto_verified_footer_failures={d}\n",
        .{
            std.mem.span(C.zlibVersion()),     counts.libz_members,               counts.vort_streams,                    counts.large_streams,
            counts.libz_suffixes,              counts.vort_suffixes,              counts.short_reads,                     counts.short_writes,
            counts.concatenated,               counts.dictionary_requests,        counts.footer_failures,                 counts.source_retries,
            counts.sink_retries,               auto_counts.libz_members,          auto_counts.vort_streams,               auto_counts.libz_suffixes,
            auto_counts.vort_suffixes,         auto_counts.dictionary_requests,   auto_counts.source_retries,             auto_counts.sink_retries,
            counts.gzip_checkpoint_cases,      counts.gzip_verified_cases,        counts.zlib_checkpoint_cases,           counts.zlib_verified_cases,
            auto_counts.zlib_checkpoint_cases, auto_counts.gzip_checkpoint_cases, auto_counts.fixed_format_restore_cases, auto_counts.zlib_verified_cases,
            auto_counts.gzip_verified_cases,   auto_counts.footer_failures,
        },
    );
    try upstream_corpus.verifyIfRequested(allocator, out, checkUpstreamFixture);
    try @import("source_preset_interop.zig").verifyIfRequested(PresetHarness, allocator, out);
}

const PresetHarness = struct {
    pub const InputState = Input;
    pub const OutputState = Output;
    pub const schedules = [_]Schedule{ tiny, uneven };
    pub const source_offset = input_offset;
    pub const sink_offset = output_offset;
    pub const detect_window_bits = auto_window_bits;
    pub const history_len = window_len;

    pub const inflate = inflateReference;
    pub const expectVortError = expectError;
    pub const expectVerifiedBoundary = checkVerifiedBoundary;
    pub const expectCompletion = checkWrappedCompletion;
};

fn checkUpstreamFixture(fixture: upstream_corpus.Fixture, counts: *upstream_corpus.Counts) !void {
    for ([_]Schedule{ tiny, uneven }) |schedule| {
        switch (fixture.spec.wrapper) {
            .raw => try checkUpstreamFormat(.raw, false, fixture, schedule, counts),
            .zlib => {
                try checkUpstreamFormat(.zlib, false, fixture, schedule, counts);
                try checkUpstreamFormat(.zlib, true, fixture, schedule, counts);
            },
            .gzip => {
                try checkUpstreamFormat(.gzip, false, fixture, schedule, counts);
                try checkUpstreamFormat(.gzip, true, fixture, schedule, counts);
            },
        }
    }
}

fn checkUpstreamFormat(comptime wrapper: Wrapper, comptime auto_detect: bool, fixture: upstream_corpus.Fixture, schedule: Schedule, counts: *upstream_corpus.Counts) !void {
    const member_len = fixture.spec.member_len;
    try checkUpstreamSlice(wrapper, auto_detect, fixture, schedule, null);
    counts.accepted += 1;

    // Cut in the first byte, near the middle, and just before completion. For
    // wrappers also stop at the end of the fixed header and before the footer.
    const header_cut, const footer_cut = switch (wrapper) {
        .raw => .{ 0, 0 },
        .zlib => .{ 2, member_len - 4 },
        .gzip => .{ 10, member_len - 8 },
    };
    const cuts = [_]usize{ 1, member_len / 2, member_len - 1, header_cut, footer_cut };
    for (cuts, 0..) |cut, i| {
        if (cut == 0 or std.mem.indexOfScalar(usize, cuts[0..i], cut) != null) continue;
        try checkUpstreamSlice(wrapper, auto_detect, fixture, schedule, cut);
        counts.truncated += 1;
    }
}

fn checkUpstreamSlice(comptime wrapper: Wrapper, comptime auto_detect: bool, fixture: upstream_corpus.Fixture, schedule: Schedule, cut: ?usize) !void {
    const wire = fixture.wire[0 .. cut orelse fixture.wire.len];
    errdefer std.log.err("upstream Deflate wrapper={s} auto={} cut={?d} read={d} write={d}", .{
        @tagName(wrapper), auto_detect, cut, schedule.read_chunk, schedule.write_chunk,
    });
    const bits = if (auto_detect) auto_window_bits else reference.bits(wrapper);
    const reply = try inflateReference(bits, wire, fixture.plain, null, schedule, null);

    const Decoder = if (auto_detect) Auto else switch (wrapper) {
        .raw => codec.RawDeflateSourceDecoder,
        .zlib => Zlib,
        .gzip => Gzip,
    };
    const expected_len = if (cut == null) fixture.plain.len else null;
    const options: Decoder.Options = if (wrapper == .raw)
        .{ .input_offset = input_offset, .input_len = wire.len, .output_offset = output_offset, .max_output_len = fixture.plain.len, .expected_output_len = expected_len }
    else
        .{ .input_offset = input_offset, .input_len = wire.len, .output_offset = output_offset, .decode = .{ .max_output_len = fixture.plain.len, .expected_output_len = expected_len, .allow_trailing_data = true } };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var input: Input = .{ .bytes = wire, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: Output = .{ .expected = fixture.plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var decoder = try Decoder.init(options, &history, &scratch);

    const result = pump(&decoder, &input, &output);
    if (cut) |end| {
        if (reply.verdict != .truncated or reply.input_read != end) return error.LibzUpstreamDeflateTruncation;
        try expectError(error.TruncatedFrame, result);
        const state = decoder.snapshot();
        if (state.done or state.input_read != end or state.output_written != reply.output_written or
            input.delivered != end or output.written != reply.output_written)
            return error.VortUpstreamDeflateTruncationProgress;
        const reads = input.read_calls;
        const writes = output.write_calls;
        try expectError(error.TruncatedFrame, pump(&decoder, &input, &output));
        if (input.read_calls != reads or output.write_calls != writes or !std.meta.eql(state, decoder.snapshot()))
            return error.VortUpstreamDeflateTruncationProgress;
        return;
    }

    if (reply.verdict != .complete or reply.input_read != fixture.spec.member_len or reply.output_written != fixture.plain.len or
        (auto_detect and reply.format != wrapper))
        return error.LibzUpstreamDeflateCompletion;
    const done = try result;
    if (auto_detect) {
        const format: codec.ZlibOrGzipFormat = if (wrapper == .zlib) .zlib else .gzip;
        if (decoder.decodeSnapshot().format != format) return error.VortAutoWrappedDecodeFormat;
    }
    if (done.input_read != reply.input_read or done.output_written != reply.output_written or
        done.next_input_offset != input_offset + reply.input_read or done.next_output_offset != output_offset + reply.output_written or
        output.written != reply.output_written or !decoder.snapshot().done)
        return error.VortUpstreamDeflateCompletion;
}

fn checkWrapper(comptime wrapper: Wrapper, allocator: std.mem.Allocator, plain: []const u8, counts: *Counts, auto_counts: *Counts) !void {
    errdefer std.log.err("wrapped source differential failed wrapper={s}", .{@tagName(wrapper)});
    const primary = plain[0..large_len];
    const reference_wire = try reference.deflate(allocator, wrapper, primary, null);
    defer allocator.free(reference_wire);
    const vort_wire = try switch (wrapper) {
        .zlib => codec.encodeZlibFixedAlloc(allocator, primary),
        .gzip => codec.encodeGzipFixedWithHeaderAlloc(allocator, primary, .{}, .{
            .extra = &.{ 0x2c, 0x00, 0x18 },
            .filename = "wrapped-source.txt",
            .comment = "short wrapper reads",
            .header_crc = true,
        }),
        .raw => unreachable,
    };
    defer allocator.free(vort_wire);

    for ([_][]const u8{ reference_wire, vort_wire }, 0..) |wire, encoder| {
        errdefer std.log.err("wrapped source differential encoder={s}", .{if (encoder == 0) "libz" else "vort"});
        try checkFooter(wrapper, wire, primary);
        const source_bytes = try std.mem.concat(allocator, u8, &.{ wire, suffix });
        defer allocator.free(source_bytes);
        for ([_]Schedule{ tiny, uneven }) |schedule| {
            errdefer std.log.err("wrapped source schedule read={d} write={d}", .{ schedule.read_chunk, schedule.write_chunk });
            const case: DecodeCase = .{
                .bytes = source_bytes,
                .wire_len = wire.len,
                .plain = primary,
                .retry_io = encoder == 0 and schedule.read_chunk == uneven.read_chunk,
            };
            try checkLibzMember(wrapper, false, case, schedule, counts);
            try checkVort(wrapper, false, case, schedule, counts);
            try checkAuto(wrapper, case, schedule, auto_counts);
        }
    }

    const second_plain = plain[large_len..];
    const second_wire = try reference.deflate(allocator, wrapper, second_plain, null);
    defer allocator.free(second_wire);
    // A split possible header at EOF is still caller-owned trailing input.
    const tail: [1]u8 = .{if (wrapper == .zlib) 0x78 else 0x1f};
    const two_members = try std.mem.concat(allocator, u8, &.{ reference_wire, second_wire, &tail });
    defer allocator.free(two_members);
    const first: DecodeCase = .{ .bytes = two_members, .wire_len = reference_wire.len, .plain = primary };
    const second: DecodeCase = .{
        .bytes = two_members[reference_wire.len..],
        .wire_len = second_wire.len,
        .plain = second_plain,
    };
    try checkLibzMember(wrapper, false, first, tiny, counts);
    try checkLibzMember(wrapper, false, second, tiny, counts);
    try checkAuto(wrapper, first, uneven, auto_counts);
    try checkVort(wrapper, false, .{
        .bytes = two_members,
        .wire_len = reference_wire.len + second_wire.len,
        .plain = plain,
        .concatenated = true,
    }, tiny, counts);
    counts.concatenated += 1;

    if (wrapper == .gzip) {
        try checkGzipMemberCheckpoints(allocator, plain, reference_wire, second_wire, counts);
        try checkGzipVerifiedSource(allocator, first, second, plain, counts);
    }
    try checkFooterFailures(wrapper, allocator, reference_wire, primary, counts);
    const members = [_]MemberSample{
        .{ .wire_len = first.wire_len, .plain = first.plain },
        .{ .wire_len = second.wire_len, .plain = second.plain },
    };
    const checkpoints = try traceAutoMembers(wrapper, two_members, &members, uneven);
    try checkAutoVerifiedSource(wrapper, allocator, first, second, plain, &checkpoints, auto_counts);
    try checkAutoMemberCheckpoints(wrapper, allocator, first, second, plain, &checkpoints, auto_counts);
}

fn checkGzipVerifiedSource(allocator: std.mem.Allocator, first: DecodeCase, second: DecodeCase, plain: []const u8, counts: *Counts) !void {
    errdefer std.log.err("verified gzip source differential failed", .{});
    const Verified = codec.GzipVerifiedSourceDecoder;
    const member_end = first.wire_len + second.wire_len;
    const first_boundary: MemberCheckpoint = .{
        .input_read = first.wire_len,
        .output_written = first.plain.len,
        .member_count = 1,
        .member_offset = 0,
        .member_output = first.plain.len,
    };
    const second_boundary: MemberCheckpoint = .{
        .input_read = member_end,
        .output_written = plain.len,
        .member_count = 2,
        .member_offset = first.wire_len,
        .member_output = second.plain.len,
    };
    const options: Gzip.Options = .{
        .input_offset = input_offset,
        .input_len = first.bytes.len,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true, .expected_output_len = plain.len, .max_output_len = plain.len },
    };
    var history: [window_len]u8 = undefined;
    var input_scratch: [127]u8 = undefined;
    const member_scratch = try allocator.alloc(u8, @max(first.plain.len, second.plain.len));
    defer allocator.free(member_scratch);

    var input: Input = .{ .bytes = first.bytes, .chunk_size = uneven.read_chunk, .fail_at = first.wire_len - 2 };
    var output: Output = .{ .expected = plain, .chunk_size = uneven.write_chunk, .fail_at = window_len + 17 };
    var decoder = try Verified.init(options, &history, &input_scratch, member_scratch);
    try expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    const at_footer = decoder.snapshot();
    if (input.failures != 1 or input.delivered != input.fail_at.? or at_footer.input_read != input.delivered or
        at_footer.decoded_output != first.plain.len or output.write_calls != 0 or decoder.checkpoint() != null)
        return error.VortVerifiedGzipUnverifiedOutput;

    input.fail_at = null;
    try expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    const blocked = decoder.snapshot();
    if (output.failures != 1 or output.short_writes == 0 or output.written != output.fail_at.? or
        blocked.input_read != first.wire_len or blocked.output_written != output.written or blocked.complete_output_written != 0 or
        blocked.pending_output != first.plain.len - output.written or decoder.checkpoint() != null)
        return error.VortVerifiedGzipSinkRetryProgress;

    output.fail_at = null;
    const delivered = input.delivered;
    try checkVerifiedBoundary(&decoder, &input, &output, first_boundary);
    if (input.delivered != delivered) return error.VortVerifiedGzipRetryReadAhead;
    try checkVerifiedBoundary(&decoder, &input, &output, second_boundary);
    try checkWrappedCompletion(try decoder.pump(input.source(), output.sink()), &output, second_boundary);
    counts.gzip_verified_cases += 1;

    const corrupted = try allocator.dupe(u8, first.bytes);
    defer allocator.free(corrupted);
    const failures = [_]struct { footer_offset: usize, err: Verified.Error }{
        .{ .footer_offset = 8, .err = error.ChecksumMismatch },
        .{ .footer_offset = 4, .err = error.SizeMismatch },
    };
    for (failures) |failure| {
        errdefer std.log.err("verified gzip source footer error={s}", .{@errorName(failure.err)});
        const corrupt_byte = &corrupted[member_end - failure.footer_offset];
        corrupt_byte.* ^= 1;
        defer corrupt_byte.* ^= 1;
        const reply = try inflateReference(reference.bits(.gzip), corrupted[first.wire_len..], second.plain, null, uneven, null);
        if (reply.verdict != .corrupt or reply.input_read != second.wire_len - failure.footer_offset + 4 or
            reply.output_written != second.plain.len)
            return error.LibzVerifiedGzipFooterFailureMismatch;

        input = .{ .bytes = corrupted, .chunk_size = uneven.read_chunk, .fail_at = null };
        output = .{ .expected = plain, .chunk_size = uneven.write_chunk, .fail_at = null };
        decoder = try Verified.init(options, &history, &input_scratch, member_scratch);
        try checkVerifiedBoundary(&decoder, &input, &output, first_boundary);
        const write_calls = output.write_calls;
        try expectError(failure.err, decoder.pump(input.source(), output.sink()));
        try expectError(failure.err, decoder.pump(input.source(), output.sink()));
        if (output.write_calls != write_calls or output.written != first_boundary.output_written or
            decoder.snapshot().complete_output_written != first_boundary.output_written)
            return error.VortVerifiedGzipCorruptOutput;
        counts.gzip_verified_cases += 1;
    }
}

const MemberSample = struct { wire_len: usize, plain: []const u8 };

fn traceAutoMembers(comptime wrapper: Wrapper, bytes: []const u8, members: anytype, schedule: Schedule) ![members.len]AutoCheckpoint {
    const format: codec.ZlibOrGzipFormat = if (wrapper == .zlib) .zlib else .gzip;
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, auto_window_bits, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&stream);
    var checkpoints: [members.len]AutoCheckpoint = undefined;
    var delivered: usize = 0;
    var input_read: usize = 0;
    var output_written: usize = 0;
    for (members, &checkpoints, 1..) |member, *checkpoint, index| {
        errdefer std.log.err("libz auto source checkpoint member={d}", .{index});
        // Keep the unread suffix and reset only the member decoder.
        if (index != 1 and C.inflateReset(&stream) != C.Z_OK) return error.LibzInflateReset;
        if (delivered - stream.avail_in != input_read) return error.LibzAutoMemberResetInput;
        const reply = try inflateReferenceMember(&stream, &delivered, auto_window_bits, bytes, member.plain, null, schedule, null);
        if (reply.verdict != .complete or reply.format != wrapper or
            reply.input_read != member.wire_len or reply.output_written != member.plain.len or
            stream.total_in != reply.input_read or stream.total_out != reply.output_written)
            return error.LibzAutoMemberBoundaryMismatch;
        checkpoint.* = .{
            .format = format,
            .input_read = input_read + reply.input_read,
            .output_written = output_written + reply.output_written,
            .member_count = index,
            .member_offset = input_read,
            .member_output = reply.output_written,
        };
        input_read += reply.input_read;
        output_written += reply.output_written;
    }
    return checkpoints;
}

fn checkAutoMemberCheckpoints(comptime wrapper: Wrapper, allocator: std.mem.Allocator, first: DecodeCase, second: DecodeCase, plain: []const u8, checkpoints: *const [2]AutoCheckpoint, counts: *Counts) !void {
    errdefer std.log.err("auto source member checkpoint wrapper={s}", .{@tagName(wrapper)});
    try checkVortAutoCheckpoints(first.bytes, plain, uneven, checkpoints);

    const empty = try reference.deflate(allocator, wrapper, "", null);
    defer allocator.free(empty);
    const bytes = try std.mem.concat(allocator, u8, &.{ first.bytes[0..first.wire_len], empty, second.bytes });
    defer allocator.free(bytes);
    const members = [_]MemberSample{
        .{ .wire_len = first.wire_len, .plain = first.plain },
        .{ .wire_len = empty.len, .plain = "" },
        .{ .wire_len = second.wire_len, .plain = second.plain },
    };
    const wide: Schedule = .{ .read_chunk = source_max, .write_chunk = tiny.write_chunk };
    const three = try traceAutoMembers(wrapper, bytes, &members, wide);
    try checkVortAutoCheckpoints(bytes, plain, wide, &three);
    if (wrapper == .zlib) counts.zlib_checkpoint_cases += 2 else counts.gzip_checkpoint_cases += 2;

    try checkAutoFixedFormatRestore(wrapper, allocator, first, second.plain, checkpoints[0]);
    counts.fixed_format_restore_cases += 1;
}

fn autoMemberOptions(bytes: []const u8, plain: []const u8, member_count: usize) Auto.Options {
    return .{
        .input_offset = input_offset,
        .input_len = bytes.len,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true, .expected_output_len = plain.len, .max_output_len = plain.len, .max_members = member_count },
    };
}

fn checkVortAutoCheckpoints(bytes: []const u8, plain: []const u8, schedule: Schedule, checkpoints: []const AutoCheckpoint) !void {
    errdefer std.log.err("auto source checkpoint members={d} read={d} write={d}", .{ checkpoints.len, schedule.read_chunk, schedule.write_chunk });
    const options = autoMemberOptions(bytes, plain, checkpoints.len);
    var input: Input = .{ .bytes = bytes, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: Output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var decoder = try Auto.init(options, &history, &scratch);
    if (decoder.detectedMemberCheckpoint() != null) return error.UnexpectedVortAutoMemberCheckpoint;
    const saved = try checkAutoMemberPause(&decoder, &input, &output, checkpoints[0]);
    try checkRemainingAutoMembers(&decoder, &input, &output, checkpoints[1..]);

    for ([_]bool{ false, true }) |from_decoder| {
        errdefer std.log.err("auto source checkpoint restore from_decoder={}", .{from_decoder});
        // Recreate caller state at the footer and discard any prefetched input.
        input = .{ .bytes = bytes, .chunk_size = schedule.read_chunk, .fail_at = null, .delivered = @intCast(saved.input_read) };
        output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null, .written = @intCast(saved.output_written) };
        @memset(&history, 0xa5);
        @memset(&scratch, 0xa5);
        decoder = if (from_decoder) blk: {
            const fresh = try AutoIncremental.init(options.decode, &history);
            break :blk try Auto.initFromDecoderAtDetectedMemberCheckpoint(.{
                .input_offset = options.input_offset,
                .input_len = options.input_len,
                .output_offset = options.output_offset,
            }, fresh, &scratch, saved);
        } else try Auto.initAtDetectedMemberCheckpoint(options, &history, &scratch, saved);
        try checkAutoMemberState(&decoder, &input, &output, saved);
        try checkRemainingAutoMembers(&decoder, &input, &output, checkpoints[1..]);
    }
}

fn checkAutoMemberPause(decoder: *Auto, input: *Input, output: *Output, expected: AutoCheckpoint) !AutoCheckpoint {
    errdefer std.log.err("auto source paused member={d}", .{expected.member_count});
    const boundary = switch (try decoder.pumpToDetectedMemberBoundary(input.source(), output.sink(), null)) {
        .member_boundary => |boundary| boundary,
        .done => return error.MissingVortAutoMemberBoundary,
    };
    if (!std.meta.eql(boundary, expected)) return error.VortAutoMemberBoundaryMismatch;
    try checkAutoMemberState(decoder, input, output, expected);
    return boundary;
}

fn checkAutoMemberState(decoder: *Auto, input: *const Input, output: *const Output, expected: AutoCheckpoint) !void {
    const current = decoder.detectedMemberCheckpoint() orelse return error.MissingVortAutoMemberCheckpoint;
    const snapshot = decoder.snapshot();
    const wrapped = decoder.decodeSnapshot();
    if (!std.meta.eql(current, expected) or wrapped.format != expected.format or
        wrapped.member_end_offset != expected.input_read or wrapped.total_input != expected.input_read or
        wrapped.total_output != expected.output_written or output.written != expected.output_written or
        snapshot.input_read != expected.input_read or input.delivered < expected.input_read or
        snapshot.buffered_input != input.delivered - expected.input_read or
        snapshot.decoded_output != expected.output_written or snapshot.output_written != expected.output_written or
        snapshot.pending_output != 0 or snapshot.done)
        return error.VortAutoMemberCheckpointMismatch;
}

fn checkRemainingAutoMembers(decoder: *Auto, input: *Input, output: *Output, checkpoints: []const AutoCheckpoint) !void {
    for (checkpoints) |checkpoint| {
        _ = try checkAutoMemberPause(decoder, input, output, checkpoint);
        if (checkpoint.member_output == 0 and input.delivered <= checkpoint.input_read)
            return error.MissingVortAutoMemberLookahead;
    }
    try checkAutoMemberCompletion(decoder, input, output, checkpoints[checkpoints.len - 1]);
}

fn checkAutoMemberCompletion(decoder: *Auto, input: *Input, output: *Output, expected: AutoCheckpoint) !void {
    const done = switch (try decoder.pumpToDetectedMemberBoundary(input.source(), output.sink(), null)) {
        .member_boundary => return error.UnexpectedVortAutoMemberBoundary,
        .done => |done| done,
    };
    try checkWrappedCompletion(done, output, expected);
    const wrapped = decoder.decodeSnapshot();
    if (wrapped.format != expected.format or wrapped.member_end_offset != expected.input_read or !wrapped.done)
        return error.VortAutoMemberCompletionMismatch;
}

fn checkAutoFixedFormatRestore(comptime wrapper: Wrapper, allocator: std.mem.Allocator, first: DecodeCase, other_plain: []const u8, saved: AutoCheckpoint) !void {
    const opposite: Wrapper = if (wrapper == .zlib) .gzip else .zlib;
    const other = try reference.deflate(allocator, opposite, other_plain, null);
    defer allocator.free(other);
    const bytes = try std.mem.concat(allocator, u8, &.{ first.bytes[0..first.wire_len], other });
    defer allocator.free(bytes);
    const tail = bytes[first.wire_len..];
    const detected = try inflateReference(auto_window_bits, tail, other_plain, null, uneven, null);
    const fixed = try inflateReference(reference.bits(wrapper), tail, "", null, uneven, null);
    if (detected.verdict != .complete or detected.format != opposite or detected.input_read != other.len or
        detected.output_written != other_plain.len or fixed.verdict != .corrupt or fixed.output_written != 0)
        return error.LibzAutoMemberFormatMismatch;

    const options = autoMemberOptions(bytes, first.plain, 2);
    var input: Input = .{ .bytes = bytes, .chunk_size = uneven.read_chunk, .fail_at = null, .delivered = @intCast(saved.input_read) };
    var output: Output = .{ .expected = first.plain, .chunk_size = uneven.write_chunk, .fail_at = null, .written = @intCast(saved.output_written) };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var restored = try Auto.initAtDetectedMemberCheckpoint(options, &history, &scratch, saved);
    try checkAutoMemberCompletion(&restored, &input, &output, saved);
    if (output.write_calls != 0) return error.VortAutoFixedFormatOutput;
}

fn checkAutoVerifiedSource(comptime wrapper: Wrapper, allocator: std.mem.Allocator, first: DecodeCase, second: DecodeCase, plain: []const u8, checkpoints: *const [2]AutoCheckpoint, counts: *Counts) !void {
    errdefer std.log.err("verified auto source differential wrapper={s}", .{@tagName(wrapper)});
    const options: AutoVerified.Options = .{
        .input_offset = input_offset,
        .input_len = first.bytes.len,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true, .expected_output_len = plain.len, .max_output_len = plain.len },
    };
    var history: [window_len]u8 = undefined;
    var input_scratch: [127]u8 = undefined;
    const member_scratch = try allocator.alloc(u8, @max(first.plain.len, second.plain.len));
    defer allocator.free(member_scratch);

    var input: Input = .{ .bytes = first.bytes, .chunk_size = uneven.read_chunk, .fail_at = null };
    var output: Output = .{ .expected = plain, .chunk_size = uneven.write_chunk, .fail_at = null };
    var decoder = try AutoVerified.init(options, &history, &input_scratch, member_scratch);
    for (checkpoints) |checkpoint| try checkVerifiedBoundary(&decoder, &input, &output, checkpoint);
    try checkWrappedCompletion(try decoder.pump(input.source(), output.sink()), &output, checkpoints[1]);
    if (wrapper == .zlib) counts.zlib_verified_cases += 1 else counts.gzip_verified_cases += 1;

    const corrupted = try allocator.dupe(u8, first.bytes);
    defer allocator.free(corrupted);
    const footer_len: usize = if (wrapper == .zlib) 4 else 8;
    corrupted[@as(usize, @intCast(checkpoints[1].input_read)) - footer_len] ^= 1;
    const reply = try inflateReference(auto_window_bits, corrupted[first.wire_len..], second.plain, null, uneven, null);
    if (reply.verdict != .corrupt or reply.format != wrapper or
        reply.input_read != second.wire_len - footer_len + 4 or reply.output_written != second.plain.len)
        return error.LibzAutoVerifiedFooterMismatch;

    // Recreate the caller at the trusted first footer, discarding any lookahead.
    const saved = checkpoints[0];
    input = .{ .bytes = corrupted, .chunk_size = uneven.read_chunk, .fail_at = null, .delivered = @intCast(saved.input_read) };
    output = .{ .expected = plain, .chunk_size = uneven.write_chunk, .fail_at = null, .written = @intCast(saved.output_written) };
    @memset(&history, 0xa5);
    @memset(&input_scratch, 0xa5);
    @memset(member_scratch, 0xa5);
    const incremental = try codec.ZlibOrGzipIncrementalDecoder.init(options.decode, &history);
    decoder = try AutoVerified.initFromDecoderAtCheckpoint(.{
        .input_offset = options.input_offset,
        .input_len = options.input_len,
        .output_offset = options.output_offset,
    }, incremental, &input_scratch, member_scratch, saved);
    try expectError(error.ChecksumMismatch, decoder.pump(input.source(), output.sink()));
    const delivered = input.delivered;
    try expectError(error.ChecksumMismatch, decoder.pump(input.source(), output.sink()));
    const rejected = decoder.snapshot();
    if (input.delivered != delivered or output.write_calls != 0 or output.written != saved.output_written or
        rejected.decoded_output != plain.len or rejected.output_written != saved.output_written or
        rejected.complete_output_written != saved.output_written or rejected.pending_output != 0 or rejected.done or
        !std.meta.eql(decoder.checkpoint(), @as(?AutoVerified.MemberCheckpoint, saved)))
        return error.VortAutoVerifiedCorruptOutput;
    counts.footer_failures += 1;
}

fn checkVerifiedBoundary(decoder: anytype, input: *Input, output: *Output, expected: @TypeOf(decoder.*).MemberCheckpoint) !void {
    errdefer std.log.err("verified source differential member={d}", .{expected.member_count});
    const boundary = switch (try decoder.pumpToMemberBoundary(input.source(), output.sink(), null)) {
        .member_boundary => |boundary| boundary,
        .done => return error.MissingVortVerifiedBoundary,
    };
    const checkpoint = decoder.checkpoint() orelse return error.MissingVortVerifiedCheckpoint;
    const snapshot = decoder.snapshot();
    if (!std.meta.eql(boundary, expected) or !std.meta.eql(checkpoint, expected) or
        snapshot.input_read != expected.input_read or input.delivered < expected.input_read or
        snapshot.decoded_output != expected.output_written or snapshot.output_written != expected.output_written or
        snapshot.complete_output_written != expected.output_written or snapshot.staged_output != 0 or
        snapshot.pending_output != 0 or output.written != expected.output_written or snapshot.done)
        return error.VortVerifiedBoundaryMismatch;
}

const GzipMember = struct {
    checkpoint: MemberCheckpoint,
    header: codec.GzipIncrementalDecoder.MemberHeader,
    filename: []const u8,
    header_end: u64,
};

fn checkGzipMemberCheckpoints(allocator: std.mem.Allocator, plain: []const u8, first: []const u8, last: []const u8, counts: *Counts) !void {
    const empty_filename = "empty-member";
    const empty = try codec.encodeGzipStoredWithHeaderAlloc(allocator, "", .{ .filename = empty_filename, .header_crc = true });
    defer allocator.free(empty);
    const bytes = try std.mem.concat(allocator, u8, &.{ first, empty, last, "\x1f" });
    defer allocator.free(bytes);

    // The wider read can deliver the empty member and bytes from the next header.
    for ([_]Schedule{ tiny, .{ .read_chunk = source_max, .write_chunk = uneven.write_chunk } }) |schedule| {
        inline for (.{ .{ Gzip, reference.bits(.gzip) }, .{ Auto, auto_window_bits } }) |mode| {
            errdefer std.log.err("gzip source checkpoint differential window_bits={d} read_chunk={d}", .{ mode[1], schedule.read_chunk });
            var filenames: [3][32]u8 = @splat(@splat(0xa5));
            var members: [3]GzipMember = undefined;
            var input_read: usize = 0;
            var output_written: usize = 0;
            for ([_][]const u8{ first, empty, last }, [_][]const u8{ plain[0..large_len], "", plain[large_len..] }, 0..) |wire, member_plain, i| {
                var header: C.gz_header = std.mem.zeroes(C.gz_header);
                header.name = &filenames[i];
                header.name_max = filenames[i].len;
                const reply = try inflateReference(mode[1], bytes[input_read..], member_plain, null, schedule, &header);
                if (reply.verdict != .complete or reply.format != .gzip or
                    reply.input_read != wire.len or reply.output_written != member_plain.len)
                    return error.LibzGzipMemberCheckpointMismatch;
                const named = header.name != null;
                const hcrc = header.hcrc != 0;
                const filename = if (named)
                    filenames[i][0 .. std.mem.indexOfScalar(u8, &filenames[i], 0) orelse return error.LibzGzipMemberFilename]
                else
                    "";
                if (named != (i == 1) or hcrc != (i == 1) or (named and !std.mem.eql(u8, filename, empty_filename)))
                    return error.LibzGzipMemberMetadata;
                const filename_bytes = if (named) filename.len + 1 else 0;
                const crc_bytes: usize = if (hcrc) 2 else 0;
                members[i] = .{
                    .checkpoint = .{
                        .input_read = input_read + reply.input_read,
                        .output_written = output_written + reply.output_written,
                        .member_count = i + 1,
                        .member_offset = input_read,
                        .member_output = reply.output_written,
                    },
                    .header = .{
                        .member_index = i,
                        .member_offset = input_read,
                        .text = header.text != 0,
                        .mtime = @intCast(header.time),
                        .extra_flags = @intCast(header.xflags),
                        .os = @intCast(header.os),
                        .has_extra = false,
                        .has_filename = named,
                        .has_comment = false,
                        .has_header_crc = hcrc,
                    },
                    .filename = filename,
                    .header_end = input_read + 10 + filename_bytes + crc_bytes,
                };
                input_read += reply.input_read;
                output_written += reply.output_written;
            }
            try checkVortGzipCheckpoints(mode[0], bytes, plain, schedule, &members);
            counts.gzip_checkpoint_cases += 1;
        }
    }
}

fn checkVortGzipCheckpoints(comptime Decoder: type, bytes: []const u8, plain: []const u8, schedule: Schedule, members: *const [3]GzipMember) !void {
    var input: Input = .{ .bytes = bytes, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: Output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var options: Decoder.Options = .{
        .input_offset = input_offset,
        .input_len = bytes.len,
        .output_offset = output_offset,
        .decode = .{ .allow_concatenated = true, .allow_trailing_data = true, .expected_output_len = plain.len, .max_output_len = plain.len },
    };
    var decoder = try Decoder.init(options, &history, &scratch);
    const checkpoint = try checkMemberPause(&decoder, &input, &output, &members[0]);
    const last = members[2].checkpoint;
    try checkWrappedCompletion(try decoder.pump(input.source(), output.sink()), &output, last);

    // A fresh reader starts at the footer end, even if the old reader prefetched beyond it.
    input.delivered = @intCast(members[0].checkpoint.input_read);
    output.written = @intCast(members[0].checkpoint.output_written);
    @memset(&history, 0xa5);
    @memset(&scratch, 0xa5);
    options.checkpoint = checkpoint;
    var resumed = try Decoder.init(options, &history, &scratch);
    const empty = try checkMemberPause(&resumed, &input, &output, &members[1]);
    if (schedule.read_chunk == source_max and input.delivered <= empty.input_read)
        return error.MissingVortGzipCheckpointLookahead;
    _ = try checkMemberPause(&resumed, &input, &output, &members[2]);
    switch (try resumed.pumpToMemberBoundary(input.source(), output.sink(), null)) {
        .done => |done| try checkWrappedCompletion(done, &output, last),
        .member_boundary => return error.UnexpectedVortGzipMemberBoundary,
    }
}

fn checkMemberPause(decoder: anytype, input: *Input, output: *Output, member: *const GzipMember) !MemberCheckpoint {
    errdefer std.log.err("gzip source checkpoint member={d}", .{member.header.member_index});
    var events: MemberEvents = .{ .member = member };
    const checkpoint = switch (try decoder.pumpToMemberBoundary(input.source(), output.sink(), .{ .context = &events, .on_event = MemberEvents.observe })) {
        .member_boundary => |checkpoint| checkpoint,
        .done => return error.MissingVortGzipMemberBoundary,
    };
    const snapshot = decoder.snapshot();
    if (!std.meta.eql(checkpoint, member.checkpoint) or output.written != checkpoint.output_written or
        snapshot.input_read != checkpoint.input_read or input.delivered < checkpoint.input_read or
        snapshot.buffered_input != input.delivered - checkpoint.input_read or snapshot.decoded_output != checkpoint.output_written or
        snapshot.output_written != checkpoint.output_written or snapshot.pending_output != 0 or snapshot.done)
        return error.VortGzipMemberCheckpointMismatch;
    if (events.invalid or !events.completed) return error.VortGzipMemberHeaderEvents;
    return checkpoint;
}

const MemberEvents = struct {
    member: *const GzipMember,
    started: bool = false,
    completed: bool = false,
    invalid: bool = false,
    filename_read: usize = 0,

    fn observe(context: ?*anyopaque, event: HeaderEvent) void {
        const self: *MemberEvents = @ptrCast(@alignCast(context.?));
        if (!self.invalid) self.invalid = !self.match(event);
    }

    fn match(self: *MemberEvents, event: HeaderEvent) bool {
        if (self.completed) return false;
        switch (event) {
            .start => |start| {
                if (self.started or !std.meta.eql(start, self.member.header)) return false;
                self.started = true;
            },
            .field => |field| {
                const remaining = self.member.filename[self.filename_read..];
                if (!self.started or field.member_index != self.member.header.member_index or field.field != .filename or
                    field.offset != self.filename_read or field.bytes.len == 0 or !std.mem.startsWith(u8, remaining, field.bytes)) return false;
                self.filename_read += field.bytes.len;
            },
            .complete => |complete| {
                if (!self.started or self.filename_read != self.member.filename.len or
                    complete.member_index != self.member.header.member_index or complete.header_end_offset != self.member.header_end) return false;
                self.completed = true;
            },
        }
        return true;
    }
};

fn checkWrappedCompletion(result: codec.RawDeflateSourceDecoder.Result, output: *const Output, last: anytype) !void {
    if (result.input_read != last.input_read or result.next_input_offset != input_offset + last.input_read or
        result.output_written != last.output_written or result.next_output_offset != output_offset + last.output_written or
        output.written != last.output_written)
        return error.VortWrappedCheckpointCompletionMismatch;
}

fn checkDictionary(allocator: std.mem.Allocator, counts: *Counts, auto_counts: *Counts) !void {
    errdefer std.log.err("wrapped source differential failed on dynamic zlib FDICT", .{});
    var prng = std.Random.DefaultPrng.init(0x6fbe_21a7_8dce_3ce1);
    var dictionary: [2048]u8 = undefined;
    prng.random().bytes(&dictionary);
    const plain = dictionary[769..];
    const wire = try reference.deflate(allocator, .zlib, plain, &dictionary);
    defer allocator.free(wire);
    if (wire.len >= plain.len / 2 or wire[1] & 0x20 == 0 or
        std.mem.readInt(u32, wire[2..6], .big) != reference.adler(&dictionary))
        return error.MissingLibzDictionaryWitness;
    try checkFooter(.zlib, wire, plain);
    const source_bytes = try std.mem.concat(allocator, u8, &.{ wire, suffix });
    defer allocator.free(source_bytes);
    const case: DecodeCase = .{
        .bytes = source_bytes,
        .wire_len = wire.len,
        .plain = plain,
        .dictionary = &dictionary,
    };
    try checkLibzMember(.zlib, false, case, uneven, counts);
    try checkVort(.zlib, false, case, uneven, counts);
    try checkAuto(.zlib, case, uneven, auto_counts);
    try checkZlibMemberCheckpoints(allocator, wire, plain, &dictionary, counts);
}

fn checkZlibMemberCheckpoints(allocator: std.mem.Allocator, dict_wire: []const u8, dict_plain: []const u8, dictionary: []const u8, counts: *Counts) !void {
    const first_plain = "source checkpoint before preset dictionary\n";
    const last_plain = "source checkpoint after preset dictionary\n";
    const first = try reference.deflate(allocator, .zlib, first_plain, null);
    defer allocator.free(first);
    const last = try reference.deflate(allocator, .zlib, last_plain, null);
    defer allocator.free(last);
    const bytes = try std.mem.concat(allocator, u8, &.{ first, dict_wire, last, "\x78" });
    defer allocator.free(bytes);
    const plain = try std.mem.concat(allocator, u8, &.{ first_plain, dict_plain, last_plain });
    defer allocator.free(plain);

    const Member = struct { wire: []const u8, plain: []const u8, dictionary: ?[]const u8 = null };
    const members = [_]Member{
        .{ .wire = first, .plain = first_plain },
        .{ .wire = dict_wire, .plain = dict_plain, .dictionary = dictionary },
        .{ .wire = last, .plain = last_plain },
    };
    for ([_]Schedule{ tiny, .{ .read_chunk = source_max, .write_chunk = uneven.write_chunk } }) |schedule| {
        errdefer std.log.err("zlib source checkpoint differential read={d} write={d}", .{ schedule.read_chunk, schedule.write_chunk });
        var checkpoints: [members.len]Zlib.MemberCheckpoint = undefined;
        var input_read: usize = 0;
        var output_written: usize = 0;
        var dictionary_offset: ?u64 = null;
        for (members, &checkpoints, 1..) |member, *checkpoint, index| {
            errdefer std.log.err("libz zlib checkpoint member={d}", .{index});
            const reply = try inflateReference(reference.bits(.zlib), bytes[input_read..], member.plain, member.dictionary, schedule, null);
            if (reply.verdict != .complete or reply.input_read != member.wire.len or reply.output_written != member.plain.len or
                (reply.dictionary_request_offset != null) != (member.dictionary != null) or
                (index == 1 and reply.overread != (schedule.read_chunk == source_max)))
                return error.LibzZlibMemberCheckpointMismatch;
            if (reply.dictionary_request_offset) |at| dictionary_offset = input_read + at;
            const member_offset = input_read;
            input_read += reply.input_read;
            output_written += reply.output_written;
            checkpoint.* = .{
                .input_read = input_read,
                .output_written = output_written,
                .member_count = index,
                .member_offset = member_offset,
                .member_output = reply.output_written,
            };
        }
        const request_offset = dictionary_offset orelse return error.MissingLibzZlibCheckpointDictionary;
        try checkVortZlibCheckpoints(bytes, plain, dictionary, schedule, &checkpoints, request_offset);
        counts.zlib_checkpoint_cases += 1;
        try checkZlibVerifiedSource(allocator, bytes, plain, dictionary, schedule, &checkpoints, request_offset, counts);
    }
}

fn zlibMemberOptions(input_len: usize, output_len: usize, member_count: usize) Zlib.Options {
    return .{
        .input_offset = input_offset,
        .input_len = input_len,
        .output_offset = output_offset,
        .decode = .{
            .allow_concatenated = true,
            .allow_trailing_data = true,
            .expected_output_len = output_len,
            .max_output_len = output_len,
            .max_members = member_count,
        },
    };
}

fn checkZlibVerifiedSource(allocator: std.mem.Allocator, bytes: []const u8, plain: []const u8, dictionary: []const u8, schedule: Schedule, checkpoints: *const [3]Zlib.MemberCheckpoint, dictionary_offset: u64, counts: *Counts) !void {
    errdefer std.log.err("verified zlib source differential failed", .{});
    const first, const member, const last = checkpoints.*;
    const member_start: usize = @intCast(first.input_read);
    const member_end: usize = @intCast(member.input_read);
    const footer_start = member_end - 4;
    const options = zlibMemberOptions(bytes.len, plain.len, checkpoints.len);
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    const member_scratch = try allocator.alloc(u8, @intCast(@max(first.member_output, member.member_output, last.member_output)));
    defer allocator.free(member_scratch);

    var input: Input = .{ .bytes = bytes, .chunk_size = schedule.read_chunk, .fail_at = footer_start };
    var output: Output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = @intCast(first.output_written + 29) };
    var decoder = try ZlibVerified.init(options, &history, &scratch, member_scratch);
    try checkVerifiedBoundary(&decoder, &input, &output, first);
    try checkVerifiedZlibDictionary(&decoder, &input, &output, first, dictionary, dictionary_offset);

    const write_calls = output.write_calls;
    const short_writes = output.short_writes;
    try expectError(error.SourceReadFailed, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    const at_footer = decoder.snapshot();
    if (input.failures != 1 or input.delivered != footer_start or at_footer.input_read != footer_start or
        at_footer.decoded_output != member.output_written or at_footer.staged_output != member.member_output or
        at_footer.pending_output != 0 or at_footer.output_written != first.output_written or
        at_footer.complete_output_written != first.output_written or output.write_calls != write_calls or
        !std.meta.eql(decoder.checkpoint(), @as(?Zlib.MemberCheckpoint, first)))
        return error.VortVerifiedZlibUnverifiedOutput;

    input.fail_at = null;
    try expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    const blocked = decoder.snapshot();
    if (output.failures != 1 or output.short_writes <= short_writes or output.written != output.fail_at.? or
        blocked.input_read != member.input_read or blocked.output_written != output.written or
        blocked.complete_output_written != first.output_written or blocked.pending_output != member.output_written - output.written or
        !std.meta.eql(decoder.checkpoint(), @as(?Zlib.MemberCheckpoint, first)))
        return error.VortVerifiedZlibSinkRetryProgress;

    output.fail_at = null;
    const delivered = input.delivered;
    try checkVerifiedBoundary(&decoder, &input, &output, member);
    if (input.delivered != delivered) return error.VortVerifiedZlibRetryReadAhead;
    try checkVerifiedBoundary(&decoder, &input, &output, last);
    try checkWrappedCompletion(try decoder.pump(input.source(), output.sink()), &output, last);
    const done = decoder.snapshot();
    if (!done.done or done.input_read != last.input_read + 1) return error.VortVerifiedZlibCompletionMismatch;
    counts.zlib_verified_cases += 1;

    const corrupted = try allocator.dupe(u8, bytes);
    defer allocator.free(corrupted);
    corrupted[footer_start] ^= 1;
    const member_plain = plain[@intCast(first.output_written)..@intCast(member.output_written)];
    const reply = try inflateReference(reference.bits(.zlib), corrupted[member_start..], member_plain, dictionary, schedule, null);
    if (reply.verdict != .corrupt or reply.input_read != member_end - member_start or reply.output_written != member_plain.len or
        reply.dictionary_request_offset != @as(usize, @intCast(dictionary_offset - first.input_read)))
        return error.LibzVerifiedZlibFooterFailureMismatch;

    input = .{ .bytes = corrupted, .chunk_size = schedule.read_chunk, .fail_at = null };
    output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    decoder = try ZlibVerified.init(options, &history, &scratch, member_scratch);
    try checkVerifiedBoundary(&decoder, &input, &output, first);
    try checkVerifiedZlibDictionary(&decoder, &input, &output, first, dictionary, dictionary_offset);
    const prior_write_calls = output.write_calls;
    try expectError(error.ChecksumMismatch, decoder.pump(input.source(), output.sink()));
    const rejected_delivered = input.delivered;
    try expectError(error.ChecksumMismatch, decoder.pump(input.source(), output.sink()));
    const rejected = decoder.snapshot();
    if (input.delivered != rejected_delivered or rejected.input_read != first.input_read + reply.input_read or
        output.write_calls != prior_write_calls or output.written != first.output_written or
        rejected.output_written != first.output_written or rejected.complete_output_written != first.output_written or
        rejected.pending_output != 0 or rejected.done or !std.meta.eql(decoder.checkpoint(), @as(?Zlib.MemberCheckpoint, first)))
        return error.VortVerifiedZlibCorruptOutput;
    counts.zlib_verified_cases += 1;
}

fn checkVerifiedZlibDictionary(decoder: *ZlibVerified, input: *Input, output: *Output, first: Zlib.MemberCheckpoint, dictionary: []const u8, dictionary_offset: u64) !void {
    const write_calls = output.write_calls;
    const id = reference.adler(dictionary);
    try expectError(error.NeedDictionary, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    try expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong preset dictionary"));
    const snapshot = decoder.snapshot();
    if (decoder.requiredDictionaryId() != id or snapshot.input_read != dictionary_offset or
        snapshot.decoded_output != first.output_written or snapshot.output_written != first.output_written or
        snapshot.complete_output_written != first.output_written or output.write_calls != write_calls or
        !std.meta.eql(decoder.checkpoint(), @as(?Zlib.MemberCheckpoint, first)))
        return error.VortVerifiedZlibDictionaryProgress;
    try decoder.provideDictionary(dictionary);
    if (decoder.requiredDictionaryId() != null) return error.VortVerifiedZlibDictionaryProgress;
}

fn checkVortZlibCheckpoints(bytes: []const u8, plain: []const u8, dictionary: []const u8, schedule: Schedule, checkpoints: *const [3]Zlib.MemberCheckpoint, dictionary_offset: u64) !void {
    var input: Input = .{ .bytes = bytes, .chunk_size = schedule.read_chunk, .fail_at = null };
    var output: Output = .{ .expected = plain, .chunk_size = schedule.write_chunk, .fail_at = null };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var options = zlibMemberOptions(bytes.len, plain.len, checkpoints.len);
    var decoder = try Zlib.init(options, &history, &scratch);
    const first = try checkZlibMemberPause(&decoder, &input, &output, checkpoints[0]);
    if ((input.delivered > first.input_read) != (schedule.read_chunk == source_max))
        return error.VortZlibCheckpointLookahead;
    try checkZlibCheckpointDictionary(&decoder, &input, &output, first, dictionary, dictionary_offset);
    try checkRemainingZlibMembers(&decoder, &input, &output, checkpoints[1..]);

    options.checkpoint = first;
    for ([_]bool{ false, true }) |configured_dictionary| {
        errdefer std.log.err("zlib source checkpoint restore configured_dictionary={}", .{configured_dictionary});
        // Recreate caller state at the footer position and read ahead again.
        input.delivered = @intCast(first.input_read);
        output.written = @intCast(first.output_written);
        @memset(&history, 0xa5);
        @memset(&scratch, 0xa5);
        decoder = if (configured_dictionary) blk: {
            const incremental = try codec.ZlibIncrementalDecoder.initWithDictionary(options.decode, &history, dictionary);
            break :blk try Zlib.initFromDecoderAtCheckpoint(.{
                .input_offset = options.input_offset,
                .input_len = options.input_len,
                .output_offset = options.output_offset,
            }, incremental, &scratch, first);
        } else try Zlib.init(options, &history, &scratch);
        const restored = decoder.memberCheckpoint() orelse return error.MissingVortZlibCheckpoint;
        if (!std.meta.eql(restored, first)) return error.VortZlibMemberCheckpointMismatch;
        if (!configured_dictionary)
            try checkZlibCheckpointDictionary(&decoder, &input, &output, first, dictionary, dictionary_offset);
        try checkRemainingZlibMembers(&decoder, &input, &output, checkpoints[1..]);
    }
}

fn checkZlibMemberPause(decoder: *Zlib, input: *Input, output: *Output, expected: Zlib.MemberCheckpoint) !Zlib.MemberCheckpoint {
    errdefer std.log.err("zlib source checkpoint member={d}", .{expected.member_count});
    const checkpoint = switch (try decoder.pumpToMemberBoundary(input.source(), output.sink(), null)) {
        .member_boundary => |checkpoint| checkpoint,
        .done => return error.MissingVortZlibMemberBoundary,
    };
    const current = decoder.memberCheckpoint() orelse return error.MissingVortZlibCheckpoint;
    const snapshot = decoder.snapshot();
    if (!std.meta.eql(checkpoint, expected) or !std.meta.eql(current, expected) or output.written != expected.output_written or
        snapshot.input_read != expected.input_read or input.delivered < expected.input_read or
        snapshot.buffered_input != input.delivered - expected.input_read or snapshot.decoded_output != expected.output_written or
        snapshot.output_written != expected.output_written or snapshot.pending_output != 0 or snapshot.done)
        return error.VortZlibMemberCheckpointMismatch;
    return checkpoint;
}

fn checkZlibCheckpointDictionary(decoder: *Zlib, input: *Input, output: *Output, first: Zlib.MemberCheckpoint, dictionary: []const u8, dictionary_offset: u64) !void {
    try expectError(error.NeedDictionary, decoder.pumpToMemberBoundary(input.source(), output.sink(), null));
    const snapshot = decoder.snapshot();
    if (decoder.requiredDictionaryId() != reference.adler(dictionary) or decoder.memberCheckpoint() != null or
        snapshot.input_read != dictionary_offset or input.delivered < dictionary_offset or snapshot.buffered_input != input.delivered - dictionary_offset or
        snapshot.decoded_output != first.output_written or snapshot.output_written != first.output_written or output.written != first.output_written)
        return error.VortZlibCheckpointDictionaryProgress;
    try decoder.provideDictionary(dictionary);
}

fn checkRemainingZlibMembers(decoder: *Zlib, input: *Input, output: *Output, checkpoints: *const [2]Zlib.MemberCheckpoint) !void {
    for (checkpoints) |checkpoint| _ = try checkZlibMemberPause(decoder, input, output, checkpoint);
    const last = checkpoints[1];
    const result = switch (try decoder.pumpToMemberBoundary(input.source(), output.sink(), null)) {
        .done => |done| done,
        .member_boundary => return error.UnexpectedVortZlibMemberBoundary,
    };
    try checkWrappedCompletion(result, output, last);
    const snapshot = decoder.snapshot();
    if (snapshot.input_read != last.input_read + 1 or !snapshot.done)
        return error.VortZlibCheckpointCompletionMismatch;
}

fn checkAuto(comptime wrapper: Wrapper, case: DecodeCase, schedule: Schedule, counts: *Counts) !void {
    errdefer std.log.err("wrapped source automatic detection failed wrapper={s}", .{@tagName(wrapper)});
    try checkLibzMember(wrapper, true, case, schedule, counts);
    try checkVort(wrapper, true, case, schedule, counts);
}

fn checkFooter(wrapper: Wrapper, wire: []const u8, plain: []const u8) !void {
    switch (wrapper) {
        .zlib => {
            if (wire.len < 6 or std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .big) != reference.adler(plain))
                return error.ZlibAdlerFooterMismatch;
        },
        .gzip => {
            if (wire.len < 18 or std.mem.readInt(u32, wire[wire.len - 8 ..][0..4], .little) != reference.crc(plain))
                return error.GzipCrcFooterMismatch;
            if (std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .little) != @as(u32, @truncate(plain.len)))
                return error.GzipSizeFooterMismatch;
        },
        .raw => unreachable,
    }
}

fn checkFooterFailures(comptime wrapper: Wrapper, allocator: std.mem.Allocator, wire: []const u8, plain: []const u8, counts: *Counts) !void {
    const corrupted = try allocator.dupe(u8, wire);
    defer allocator.free(corrupted);
    const checksum_offset = wire.len - @as(usize, if (wrapper == .zlib) 4 else 8);
    corrupted[checksum_offset] ^= 1;
    try checkFooterFailure(wrapper, corrupted, plain, .corrupt, error.ChecksumMismatch, counts);
    if (wrapper == .gzip) {
        corrupted[checksum_offset] ^= 1;
        corrupted[wire.len - 4] ^= 1;
        try checkFooterFailure(wrapper, corrupted, plain, .corrupt, error.SizeMismatch, counts);
    }
    try checkFooterFailure(wrapper, wire[0 .. wire.len - 1], plain, .truncated, error.TruncatedFrame, counts);
}

fn checkFooterFailure(comptime wrapper: Wrapper, bytes: []const u8, plain: []const u8, verdict: Verdict, expected_error: anyerror, counts: *Counts) !void {
    errdefer std.log.err("wrapped source differential footer error={s}", .{@errorName(expected_error)});
    const expected_read = if (wrapper == .gzip and expected_error == error.ChecksumMismatch) bytes.len - 4 else bytes.len;
    const reply = try inflateReference(reference.bits(wrapper), bytes, plain, null, uneven, null);
    if (reply.verdict != verdict or reply.input_read != expected_read or reply.output_written != plain.len)
        return error.LibzFooterFailureMismatch;
    try checkVort(wrapper, false, .{
        .bytes = bytes,
        .wire_len = bytes.len,
        .plain = plain,
        .expected_error = expected_error,
    }, uneven, counts);
    counts.footer_failures += 1;
}

const Verdict = enum { complete, corrupt, truncated };
const ReferenceResult = struct {
    verdict: Verdict,
    format: ?Wrapper,
    input_read: usize,
    output_written: usize,
    overread: bool,
    dictionary_request_offset: ?usize,
};

fn checkLibzMember(wrapper: Wrapper, auto_detect: bool, case: DecodeCase, schedule: Schedule, counts: *Counts) !void {
    const bits = if (auto_detect) auto_window_bits else reference.bits(wrapper);
    const reply = try inflateReference(bits, case.bytes, case.plain, case.dictionary, schedule, null);
    if (reply.verdict != .complete or reply.input_read != case.wire_len or reply.output_written != case.plain.len or
        (reply.dictionary_request_offset != null) != (case.dictionary != null) or (auto_detect and reply.format != wrapper))
        return error.LibzWrappedDecodeMismatch;
    counts.libz_members += 1;
    counts.libz_suffixes += @intFromBool(reply.overread);
}

fn inflateReference(bits: c_int, bytes: []const u8, plain: []const u8, dictionary: ?[]const u8, schedule: Schedule, header_capture: ?*C.gz_header) !ReferenceResult {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, bits, C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.LibzInflateInit;
    defer _ = C.inflateEnd(&stream);
    var delivered: usize = 0;
    return inflateReferenceMember(&stream, &delivered, bits, bytes, plain, dictionary, schedule, header_capture);
}

fn inflateReferenceMember(stream: *C.z_stream, delivered: *usize, bits: c_int, bytes: []const u8, plain: []const u8, dictionary: ?[]const u8, schedule: Schedule, header_capture: ?*C.gz_header) !ReferenceResult {
    var detected_header: C.gz_header = std.mem.zeroes(C.gz_header);
    const header = header_capture orelse &detected_header;
    if ((bits == auto_window_bits or header_capture != null) and C.inflateGetHeader(stream, header) != C.Z_OK)
        return error.LibzInflateGetHeader;
    const member_offset = delivered.* - stream.avail_in;
    var written: usize = 0;
    var dictionary_request_offset: ?usize = null;
    var output: [sink_max]u8 = undefined;
    const verdict: Verdict = while (true) {
        if (stream.avail_in == 0 and delivered.* < bytes.len) {
            const n = @min(bytes.len - delivered.*, schedule.read_chunk);
            stream.next_in = @constCast(bytes[delivered.*..].ptr);
            stream.avail_in = @intCast(n);
            delivered.* += n;
        }
        const before = stream.avail_in;
        stream.next_out = &output;
        stream.avail_out = @intCast(schedule.write_chunk);
        const status = C.inflate(stream, C.Z_NO_FLUSH);
        const n = schedule.write_chunk - stream.avail_out;
        if (n > plain.len - written or !std.mem.eql(u8, output[0..n], plain[written..][0..n]))
            return error.LibzWrappedDecodeOutput;
        written += n;
        switch (status) {
            C.Z_STREAM_END => break .complete,
            C.Z_DATA_ERROR => break .corrupt,
            C.Z_NEED_DICT => {
                const dict = dictionary orelse return error.UnexpectedLibzDictionary;
                // Z_NEED_DICT can return before inflate updates total_in.
                const request_offset = delivered.* - stream.avail_in - member_offset;
                if (dictionary_request_offset != null or written != 0 or request_offset != 6 or
                    stream.adler != reference.adler(dict))
                    return error.LibzDictionaryProgress;
                // A long preset's DICTID includes the prefix outside the retained window.
                const wrong = if (dict.len > window_len) dict[1..] else "wrong preset dictionary";
                if (C.inflateSetDictionary(stream, wrong.ptr, @intCast(wrong.len)) != C.Z_DATA_ERROR or
                    C.inflateSetDictionary(stream, dict.ptr, @intCast(dict.len)) != C.Z_OK)
                    return error.LibzDictionary;
                dictionary_request_offset = request_offset;
            },
            C.Z_OK, C.Z_BUF_ERROR => if (before == stream.avail_in and n == 0) {
                if (stream.avail_in == 0 and delivered.* == bytes.len) break .truncated;
                return error.LibzInflateNoProgress;
            },
            else => return error.LibzInflate,
        }
    };
    const input_read = delivered.* - stream.avail_in;
    if (delivered.* != 0 and stream.next_in != bytes.ptr + input_read) return error.LibzWrappedDecodeUnusedInput;
    return .{
        .verdict = verdict,
        .format = switch (header.done) {
            -1 => .zlib,
            1 => .gzip,
            else => null,
        },
        .input_read = input_read - member_offset,
        .output_written = written,
        .overread = delivered.* > input_read,
        .dictionary_request_offset = dictionary_request_offset,
    };
}

const Input = struct {
    bytes: []const u8,
    chunk_size: usize,
    fail_at: ?usize,
    delivered: usize = 0,
    read_calls: usize = 0,
    short_reads: usize = 0,
    failures: usize = 0,

    pub fn source(self: *Input) Source {
        return .{ .context = self, .len = input_offset + self.bytes.len + 11, .read_at = readAt, .max_read_size = source_max };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Input = @ptrCast(@alignCast(raw));
        self.read_calls += 1;
        if (offset != input_offset + self.delivered or output.len == 0 or
            output.len > @min(source_max, self.bytes.len - self.delivered))
            return error.SourceReadFailed;
        var n = @min(output.len, self.chunk_size);
        if (self.fail_at) |limit| {
            if (self.delivered == limit) {
                self.failures += 1;
                return error.SourceReadFailed;
            }
            n = @min(n, limit - self.delivered);
        }
        @memcpy(output[0..n], self.bytes[self.delivered..][0..n]);
        self.delivered += n;
        self.short_reads += @intFromBool(n < output.len);
        return n;
    }
};

const Output = struct {
    expected: []const u8,
    chunk_size: usize,
    fail_at: ?usize,
    written: usize = 0,
    write_calls: usize = 0,
    short_writes: usize = 0,
    failures: usize = 0,

    pub fn sink(self: *Output) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = sink_max };
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Output = @ptrCast(@alignCast(raw));
        self.write_calls += 1;
        if (offset != output_offset + self.written or bytes.len == 0 or bytes.len > sink_max or
            bytes.len > self.expected.len - self.written)
            return error.SinkWriteFailed;
        var n = @min(bytes.len, self.chunk_size);
        if (self.fail_at) |limit| {
            if (self.written == limit) {
                self.failures += 1;
                return error.SinkWriteFailed;
            }
            n = @min(n, limit - self.written);
        }
        if (!std.mem.eql(u8, bytes[0..n], self.expected[self.written..][0..n])) return error.SinkWriteFailed;
        self.written += n;
        self.short_writes += @intFromBool(n < bytes.len);
        return n;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

const DecodeCase = struct {
    bytes: []const u8,
    wire_len: usize,
    plain: []const u8,
    concatenated: bool = false,
    dictionary: ?[]const u8 = null,
    retry_io: bool = false,
    expected_error: ?anyerror = null,
};

fn checkVort(comptime wrapper: Wrapper, comptime auto_detect: bool, case: DecodeCase, schedule: Schedule, counts: *Counts) !void {
    const Decoder = if (auto_detect) codec.ZlibOrGzipSourceDecoder else switch (wrapper) {
        .zlib => codec.ZlibSourceDecoder,
        .gzip => codec.GzipSourceDecoder,
        .raw => unreachable,
    };
    var input: Input = .{
        .bytes = case.bytes,
        .chunk_size = schedule.read_chunk,
        .fail_at = if (case.retry_io) case.wire_len - 2 else null,
    };
    var output: Output = .{
        .expected = case.plain,
        .chunk_size = schedule.write_chunk,
        .fail_at = if (case.retry_io) window_len + 17 else null,
    };
    var history: [window_len]u8 = undefined;
    var scratch: [127]u8 = undefined;
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .input_len = case.bytes.len,
        .output_offset = output_offset,
        .decode = .{
            .max_output_len = case.plain.len,
            .expected_output_len = case.plain.len,
            .allow_concatenated = case.concatenated,
            .allow_trailing_data = true,
        },
    }, &history, &scratch);

    var result = pump(&decoder, &input, &output);
    if (comptime wrapper == .zlib) {
        if (case.dictionary) |dictionary| {
            try expectError(error.NeedDictionary, result);
            const id = reference.adler(dictionary);
            if (decoder.requiredDictionaryId() != id or decoder.snapshot().input_read != 6 or output.written != 0)
                return error.VortDictionaryProgress;
            try expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong preset dictionary"));
            if (decoder.requiredDictionaryId() != id) return error.VortDictionaryProgress;
            try decoder.provideDictionary(dictionary);
            if (decoder.requiredDictionaryId() != null) return error.VortDictionaryProgress;
            counts.dictionary_requests += 1;
            result = pump(&decoder, &input, &output);
        }
    }
    if (case.retry_io) {
        try expectError(error.SinkWriteFailed, result);
        const blocked = decoder.snapshot();
        if (output.failures != 1 or output.written != output.fail_at.? or blocked.output_written != output.written or
            blocked.pending_output == 0 or blocked.decoded_output != blocked.output_written + blocked.pending_output or blocked.done)
            return error.VortSinkFailureProgress;
        output.fail_at = null;
        counts.sink_retries += 1;

        try expectError(error.SourceReadFailed, pump(&decoder, &input, &output));
        const at_footer = decoder.snapshot();
        if (input.failures != 1 or input.delivered != input.fail_at.? or at_footer.input_read != input.delivered or
            at_footer.output_written != case.plain.len or at_footer.buffered_input != 0 or at_footer.done)
            return error.VortSourceFailureProgress;
        input.fail_at = null;
        counts.source_retries += 1;
        result = pump(&decoder, &input, &output);
    }
    if (case.expected_error) |expected| {
        try expectError(expected, result);
        if (decoder.snapshot().done) return error.VortFooterFailureProgress;
        try expectError(expected, pump(&decoder, &input, &output));
        return;
    }

    const done = try result;
    const snapshot = decoder.snapshot();
    if (comptime auto_detect) {
        const format: codec.ZlibOrGzipFormat = if (wrapper == .zlib) .zlib else .gzip;
        if (decoder.decodeSnapshot().format != format) return error.VortAutoWrappedDecodeFormat;
    }
    const accepted = case.wire_len + @as(usize, @intFromBool(case.concatenated));
    if (done.input_read != case.wire_len or done.next_input_offset != input_offset + case.wire_len or
        done.output_written != case.plain.len or done.next_output_offset != output_offset + case.plain.len or
        output.written != case.plain.len or !snapshot.done or snapshot.input_read != accepted or
        input.delivered < accepted or snapshot.buffered_input != input.delivered - accepted or snapshot.output_written != case.plain.len or
        snapshot.decoded_output != case.plain.len or snapshot.pending_output != 0)
        return error.VortWrappedDecodeProgress;
    counts.vort_streams += 1;
    counts.large_streams += @intFromBool(case.plain.len > window_len);
    counts.vort_suffixes += @intFromBool(input.delivered > case.wire_len);
    counts.short_reads += input.short_reads;
    counts.short_writes += output.short_writes;
}

fn expectError(expected: anyerror, result: anytype) !void {
    if (result) |_| return error.MissingVortWrappedDecodeError else |err| {
        if (err != expected) {
            std.log.err("expected Vort error={s} observed={s}", .{ @errorName(expected), @errorName(err) });
            return err;
        }
    }
}

fn pump(decoder: anytype, input: *Input, output: *Output) @TypeOf(decoder.*).Error!codec.RawDeflateSourceDecoder.Result {
    return decoder.pump(input.source(), output.sink());
}
