//! Compare Source block pauses and raw suffix restarts with libz.
const std = @import("std");
const codec = @import("codec");
const reference = @import("checkpoint_reference.zig");
const restart = @import("checkpoint_restart.zig");
const Raw = codec.RawDeflateIncrementalFixedLiteralDecoder;
const Auto = codec.ZlibOrGzipSourceDecoder;
const pump_params = @typeInfo(@TypeOf(Auto.pump)).@"fn".params;
const Source = pump_params[1].type.?;
const Sink = pump_params[2].type.?;

const input_offset: u64 = (1 << 32) + 17;
const output_offset: u64 = (1 << 33) + 19;
const pattern = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEF";
const input_scratch_len = 128;
const schedules = [_]Schedule{ .{ .read_chunk = 1, .write_chunk = 1 }, .{ .read_chunk = input_scratch_len, .write_chunk = 17 } };
const Schedule = struct { read_chunk: usize, write_chunk: usize };

const Counts = struct {
    runs: usize = 0,
    restarts: usize = 0,
    nonaligned: usize = 0,
    full_window: usize = 0,
    zero_output: usize = 0,
    prefetched: usize = 0,
    rejected_checksums: usize = 0,
};

pub const HeaderCounts = struct {
    runs: usize = 0,
    kinds: [std.enums.values(reference.BlockKind).len]usize = @splat(0),
    prefetched: usize = 0,
    at_output_limit: usize = 0,

    pub fn report(self: HeaderCounts, out: *std.Io.Writer) !void {
        for (self.kinds) |count| if (count == 0) return error.MissingSourceBlockHeaderKind;
        if (self.prefetched == 0 or self.at_output_limit == 0) return error.MissingSourceBlockHeaderCoverage;
        try out.print(
            "deflate_source_block_header_interop_ok runs={d} stored={d} fixed={d} dynamic={d} prefetched={d} at_output_limit={d}\n",
            .{ self.runs, self.kinds[@intFromEnum(reference.BlockKind.stored)], self.kinds[@intFromEnum(reference.BlockKind.fixed)], self.kinds[@intFromEnum(reference.BlockKind.dynamic)], self.prefetched, self.at_output_limit },
        );
    }
};

pub fn verifyHeaders(comptime wrapper: reference.Wrapper, allocator: std.mem.Allocator, wire: []const u8, plain: []const u8, headers: []const reference.HeaderEnd, counts: *HeaderCounts) !void {
    const bytes = try std.mem.concat(allocator, u8, &.{ wire, "trailing bytes beyond the member" });
    defer allocator.free(bytes);
    const Direct = switch (wrapper) {
        .raw => codec.RawDeflateSourceDecoder,
        .zlib => codec.ZlibSourceDecoder,
        .gzip => codec.GzipSourceDecoder,
    };
    for (schedules) |schedule| {
        try checkHeaders(Direct, bytes, wire.len, plain, headers, schedule, counts);
        if (wrapper != .raw) try checkHeaders(Auto, bytes, wire.len, plain, headers, schedule, counts);
    }
}

fn checkHeaders(comptime Decoder: type, bytes: []const u8, wire_len: usize, plain: []const u8, headers: []const reference.HeaderEnd, schedule: Schedule, counts: *HeaderCounts) !void {
    errdefer std.log.err("source block headers decoder={s} plain={d} read_chunk={d} write_chunk={d}", .{ @typeName(Decoder), plain.len, schedule.read_chunk, schedule.write_chunk });
    var callbacks: Callbacks = .{ .bytes = bytes, .plain = plain, .schedule = schedule };
    const source: Source = .{ .context = &callbacks, .len = input_offset + bytes.len, .read_at = Callbacks.readAt };
    const sink: Sink = .{ .context = &callbacks, .write_at = Callbacks.writeAt, .set_len = Callbacks.setLen };
    var history: [Raw.required_history_len]u8 = undefined;
    var scratch: [input_scratch_len]u8 = undefined;
    const is_raw = Decoder == codec.RawDeflateSourceDecoder;
    var decoder = if (is_raw) try Decoder.init(.{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .expected_output_len = plain.len,
        .max_output_len = plain.len,
    }, &history, &scratch) else try Decoder.init(.{
        .input_offset = input_offset,
        .output_offset = output_offset,
        .decode = .{ .expected_output_len = plain.len, .max_output_len = plain.len, .allow_trailing_data = true },
    }, &history, &scratch);

    for (headers) |header| {
        const expected = header.position;
        errdefer std.log.err("source block header {s} expected bits={d} output={d}", .{ @tagName(header.kind), expected.bits, expected.output });
        const paused = if (is_raw) try decoder.pumpToBlockHeaderEnd(source, sink) else try decoder.pumpToBlockHeaderEnd(source, sink, null);
        const at = switch (paused) {
            .block_header => |at| at,
            .done => return error.MissingSourceBlockHeader,
        };
        if (at.compressed_byte_offset != expected.bits / 8 or at.compressed_bit_offset != expected.bits % 8 or at.decoded_offset != expected.output)
            return error.SourceBlockHeaderPositionMismatch;
        const snapshot = decoder.snapshot();
        if (callbacks.written != expected.output or snapshot.pending_output != 0 or snapshot.done or
            snapshot.output_written != expected.output or snapshot.decoded_output != expected.output or
            snapshot.input_read < (expected.bits + 7) / 8 or snapshot.input_read + snapshot.buffered_input != callbacks.read)
            return error.SourceBlockHeaderProgressMismatch;
        counts.kinds[@intFromEnum(header.kind)] += 1;
        counts.prefetched += @intFromBool(snapshot.buffered_input != 0);
        counts.at_output_limit += @intFromBool(expected.output == plain.len);
    }

    const completion = if (is_raw) try decoder.pumpToBlockHeaderEnd(source, sink) else try decoder.pumpToBlockHeaderEnd(source, sink, null);
    const done = switch (completion) {
        .block_header => return error.UnexpectedSourceBlockHeader,
        .done => |done| done,
    };
    if (done.input_read != wire_len or done.next_input_offset != input_offset + wire_len or
        done.output_written != plain.len or done.next_output_offset != output_offset + plain.len or callbacks.written != plain.len)
        return error.SourceBlockHeaderCompletionMismatch;
    counts.runs += 1;
}

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    const repeated = pattern ** 2;
    const chunk_len = Raw.required_history_len + 257;
    const long = try allocator.alloc(u8, 2 * chunk_len);
    defer allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = pattern[i % pattern.len];

    var counts: Counts = .{};
    var first_bits: [2]usize = undefined;
    inline for (.{ reference.Wrapper.zlib, reference.Wrapper.gzip }, 0..) |wrapper, i| {
        const wire = try reference.encodeTwoBlocks(allocator, wrapper, pattern, pattern);
        defer allocator.free(wire);
        first_bits[i] = try checkFixture(wrapper, allocator, wire, repeated, true, &counts);

        const mixed = try reference.encode(allocator, wrapper, long, chunk_len, .mixed_tail, reference.C.Z_FIXED);
        defer allocator.free(mixed);
        _ = try checkFixture(wrapper, allocator, mixed, long, false, &counts);
    }
    if (counts.runs != 16 or counts.rejected_checksums != 8 or counts.nonaligned == 0 or
        counts.full_window == 0 or counts.zero_output == 0 or counts.prefetched == 0)
        return error.MissingWrappedSourceBlockCoverage;
    try out.print(
        "deflate_wrapped_source_block_interop_ok runs={d} restarts={d} nonaligned={d} full_window={d} " ++
            "zero_output={d} prefetched={d} rejected_checksums={d} history_dependent_fixtures=2 zlib_first_bits={d} gzip_first_bits={d}\n",
        .{ counts.runs, counts.restarts, counts.nonaligned, counts.full_window, counts.zero_output, counts.prefetched, counts.rejected_checksums, first_bits[0], first_bits[1] },
    );
}

const Fixture = struct {
    bytes: []const u8,
    wire_len: usize,
    plain: []const u8,
    trace: reference.Trace,
};

fn checkFixture(comptime wrapper: reference.Wrapper, a: std.mem.Allocator, wire: []const u8, plain: []const u8, history_dependent: bool, counts: *Counts) !usize {
    errdefer std.log.err("source block fixture wrapper={s} plain={d}", .{ @tagName(wrapper), plain.len });
    const trace = try reference.boundaries(a, wrapper, wire, plain);
    defer a.free(trace.checkpoints);
    const auto_trace = try reference.detectedBoundaries(a, wire, plain);
    defer a.free(auto_trace.checkpoints);
    if (trace.checkpoints.len == 0) return error.MissingLibzSourceBlockBoundary;
    const first = trace.checkpoints[0];
    if (history_dependent) {
        if (trace.checkpoints.len != 1 or first.output != pattern.len or first.bits % 8 == 0)
            return error.UnexpectedLibzSourceBlockBoundary;
        var output: [pattern.len + 1]u8 = undefined;
        if (reference.verifyRestart(wire, first.bits / 8, @truncate(first.bits), &.{}, plain[first.output..], &output)) |_| {
            return error.HistoryIndependentLibzSourceSuffix;
        } else |err| {
            if (err != error.LibzRestartMismatch) return err;
        }
    }

    const bytes = try std.mem.concat(a, u8, &.{ wire, "trailing bytes beyond the member" });
    defer a.free(bytes);
    const Direct = if (wrapper == .zlib) codec.ZlibSourceDecoder else codec.GzipSourceDecoder;
    for ([_]bool{ false, true }) |corrupt| {
        if (corrupt) {
            if (!history_dependent) break;
            const footer_len: usize = if (wrapper == .zlib) 4 else 8;
            bytes[wire.len - footer_len] ^= 1;
            if (try @import("incremental_relaxed/reference.zig").inflate(wrapper, bytes[0..wire.len]) != .data)
                return error.LibzAcceptedBadSourceChecksum;
        }
        inline for (.{ Direct, Auto }) |Decoder| {
            const fixture: Fixture = .{ .bytes = bytes, .wire_len = wire.len, .plain = plain, .trace = if (Decoder == Auto) auto_trace else trace };
            for (schedules) |schedule| {
                errdefer std.log.err("source block decoder={s} read_chunk={d} write_chunk={d} corrupt={}", .{ @typeName(Decoder), schedule.read_chunk, schedule.write_chunk, corrupt });
                try checkDecoder(wrapper, Decoder, a, fixture, schedule, corrupt, counts);
            }
        }
    }
    return first.bits;
}

fn checkDecoder(comptime wrapper: reference.Wrapper, comptime Decoder: type, a: std.mem.Allocator, fixture: Fixture, schedule: Schedule, corrupt: bool, counts: *Counts) !void {
    var callbacks: Callbacks = .{ .bytes = fixture.bytes, .plain = fixture.plain, .schedule = schedule };
    const source: Source = .{ .context = &callbacks, .len = input_offset + fixture.bytes.len + 11, .read_at = Callbacks.readAt };
    const sink: Sink = .{ .context = &callbacks, .write_at = Callbacks.writeAt, .set_len = Callbacks.setLen };
    var history: [Raw.required_history_len]u8 = undefined;
    var scratch: [input_scratch_len]u8 = undefined;
    var decoder = try Decoder.init(.{
        .input_offset = input_offset,
        .input_len = fixture.bytes.len,
        .output_offset = output_offset,
        .decode = .{ .expected_output_len = fixture.plain.len, .max_output_len = fixture.plain.len, .allow_trailing_data = true },
    }, &history, &scratch);

    var previous_output: usize = 0;
    for (fixture.trace.checkpoints) |expected| {
        errdefer std.log.err("source block checkpoint expected bits={d} output={d}", .{ expected.bits, expected.output });
        const at = switch (try decoder.pumpToBlockBoundary(source, sink, null)) {
            .block_boundary => |at| at,
            .done => return error.MissingSourceBlockBoundary,
        };
        const snapshot = decoder.snapshot();
        if (at.compressed_byte_offset != expected.bits / 8 or at.compressed_bit_offset != expected.bits % 8 or at.decoded_offset != expected.output) {
            std.log.err("source block checkpoint actual byte={d} bit={d} output={d}", .{ at.compressed_byte_offset, at.compressed_bit_offset, at.decoded_offset });
            return error.SourceBlockPositionMismatch;
        }
        if (callbacks.written != expected.output or snapshot.pending_output != 0 or snapshot.done or
            snapshot.output_written != expected.output or snapshot.decoded_output != expected.output or
            snapshot.input_read < (expected.bits + 7) / 8 or snapshot.input_read + snapshot.buffered_input != callbacks.read)
            return error.SourceBlockProgressMismatch;
        if (Decoder == Auto) {
            const format: codec.ZlibOrGzipFormat = if (wrapper == .zlib) .zlib else .gzip;
            if (decoder.decodeSnapshot().format != format) return error.SourceBlockDetectedFormatMismatch;
        }

        try restart.verify(a, &decoder, fixture.bytes[0..fixture.wire_len], fixture.plain, at, fixture.trace.final_eob_bits);
        counts.restarts += 1;
        counts.nonaligned += @intFromBool(at.compressed_bit_offset != 0);
        counts.full_window += @intFromBool(expected.output > Raw.required_history_len);
        counts.zero_output += @intFromBool(expected.output == previous_output);
        counts.prefetched += @intFromBool(snapshot.buffered_input != 0);
        previous_output = expected.output;
    }

    const result = decoder.pumpToBlockBoundary(source, sink, null);
    if (corrupt) {
        if (result) |_| return error.SourceBlockAcceptedBadChecksum else |err| {
            if (err != error.ChecksumMismatch) return err;
        }
        const snapshot = decoder.snapshot();
        if (snapshot.done or snapshot.decoded_output != fixture.plain.len) return error.SourceBlockChecksumProgressMismatch;
        counts.rejected_checksums += 1;
        return;
    }
    const done = switch (try result) {
        .block_boundary => return error.UnexpectedSourceBlockBoundary,
        .done => |done| done,
    };
    const snapshot = decoder.snapshot();
    if (done.input_read != fixture.wire_len or done.next_input_offset != input_offset + fixture.wire_len or
        done.output_written != fixture.plain.len or done.next_output_offset != output_offset + fixture.plain.len or
        callbacks.written != fixture.plain.len or !snapshot.done or snapshot.input_read != fixture.wire_len or
        snapshot.input_read + snapshot.buffered_input != callbacks.read or snapshot.pending_output != 0)
        return error.SourceBlockCompletionMismatch;
    counts.runs += 1;
}

const Callbacks = struct {
    bytes: []const u8,
    plain: []const u8,
    schedule: Schedule,
    read: usize = 0,
    written: usize = 0,

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Callbacks = @ptrCast(@alignCast(raw));
        const remaining = self.bytes[self.read..];
        if (offset != input_offset + self.read or output.len > remaining.len) return error.SourceReadFailed;
        const n = @min(output.len, self.schedule.read_chunk);
        @memcpy(output[0..n], remaining[0..n]);
        self.read += n;
        return n;
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Callbacks = @ptrCast(@alignCast(raw));
        const remaining = self.plain[self.written..];
        if (offset != output_offset + self.written or bytes.len > remaining.len) return error.SinkWriteFailed;
        const n = @min(bytes.len, self.schedule.write_chunk);
        if (!std.mem.eql(u8, bytes[0..n], remaining[0..n])) return error.SinkWriteFailed;
        self.written += n;
        return n;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};
