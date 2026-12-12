//! A libbrotli-produced witness whose actual distance crosses the RFC window.
const std = @import("std");
const vort = @import("vort");
const fixture = @import("source_decode_fixture.zig");
const libbrotli = @import("libbrotli_runtime.zig");
const source_replay = @import("source_replay.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

const window_bits = 25;
const standard_limit = (1 << 24) - 16;
const distance = 17 * 1024 * 1024 + 57;
const copy_len = 256;

pub fn verify(a: std.mem.Allocator, out: *std.Io.Writer, reference: *const libbrotli.Runtime) !void {
    const plain = try a.alloc(u8, distance + copy_len);
    defer a.free(plain);
    // Distinguish the distant copy from nearby repeated bytes and zero padding.
    var state: u64 = 0x8e7c9a5138d4620b;
    for (plain[0..copy_len]) |*byte| {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        byte.* = @truncate(state >> 24);
    }
    @memset(plain[copy_len..distance], 0);
    @memcpy(plain[distance..], plain[0..copy_len]);
    const wire = try reference.encodeOperationsAlloc(a, &.{.{ .finish = plain }}, .{
        .quality = 5,
        .lgwin = window_bits,
        .lgblock = 0,
        .large_window = true,
        .npostfix = 0,
        .ndirect = 0,
    });
    defer a.free(wire);

    const stage = try a.alloc(u8, plain.len);
    defer a.free(stage);
    try reference.decodeLargeWindow(wire, stage);
    if (!std.mem.eql(u8, plain, stage)) return error.ReferenceDecodeOutput;
    try std.testing.expectError(error.ReferenceDecodeFailed, reference.decode(wire, stage));
    try std.testing.expectError(error.ReferenceDecodeFailed, reference.decodeLargeWindow(wire[0 .. wire.len - 1], stage));

    const history = try a.alloc(u8, plain.len);
    defer a.free(history);
    const decode: vort.BrotliDecodeOptions = .{ .allow_large_window = true, .max_window_bits = window_bits };
    const summary = try vort.brSummarizeStreamLimitedWithHistoryAndOptions(wire, history, plain.len, decode);
    if (!summary.large_window or summary.window_bits != window_bits or summary.decoded_bytes != plain.len or
        summary.max_lz77_distance != distance or summary.max_lz77_distance <= standard_limit)
        return error.MissingLargeWindowCopy;

    var coverage: source_replay.Coverage = .{};
    for (std.enums.values(fixture.Schedule)) |schedule| {
        var replay: source_replay.Case = .{ .wire = wire, .plain = plain, .decode = decode };
        try source_replay.check(a, history[0..distance], stage, replay, schedule, &coverage);
        replay.end = .{ .truncated = 1 };
        try source_replay.check(a, history[0..distance], stage, replay, schedule, &coverage);
        replay.end = .{ .truncated = wire.len - 1 };
        try source_replay.check(a, history[0..distance], stage, replay, schedule, &coverage);
        replay.end = .history_exhausted;
        try source_replay.check(a, history[0 .. distance - 1], stage, replay, schedule, &coverage);
        replay.end = .window_limit;
        replay.decode.max_window_bits = window_bits - 1;
        try source_replay.check(a, history[0..distance], stage, replay, schedule, &coverage);
        replay.end = .window_opt_in;
        replay.decode = .{};
        try source_replay.check(a, history[0..distance], stage, replay, schedule, &coverage);
    }

    try checkChained(a, wire, plain, history[0..distance], stage, decode);
    const plain_hash = digest(plain);
    const wire_hash = digest(wire);
    const receipt = .{
        .libbrotli_version = reference.decoder_version(),
        .window_bits = summary.window_bits,
        .meta_blocks = summary.compressed_meta_block_count,
        .plain_bytes = plain.len,
        .plain_sha256 = &plain_hash,
        .wire_bytes = wire.len,
        .wire_sha256 = &wire_hash,
        .distance = summary.max_lz77_distance,
        .coverage = coverage,
        .chained_transitions = 4,
    };
    try out.writeAll("br_source_large_window_json: ");
    try std.json.Stringify.value(receipt, .{}, out);
    try out.writeByte('\n');
}

fn checkChained(a: std.mem.Allocator, wire: []const u8, plain: []const u8, history: []u8, stage: []u8, decode: vort.BrotliDecodeOptions) !void {
    const head = "before";
    const tail = "after";
    const first = try vort.br.encodeStoredStreamAlloc(a, head);
    defer a.free(first);
    const last = try vort.br.encodeStoredStreamAlloc(a, tail);
    defer a.free(last);
    const joined = try std.mem.concat(a, u8, &.{ first, wire, last });
    defer a.free(joined);
    const output = try std.mem.concat(a, u8, &.{ head, plain, tail });
    defer a.free(output);

    const Decoder = vort.BrotliCopySourceDecoder;
    inline for (.{ false, true }) |verified| {
        errdefer std.log.err("Brotli Large Window chained replay verified={}", .{verified});
        var short_history: [head.len]u8 = undefined;
        var page: [257]u8 = undefined;
        var input: fixture.Input = .{ .bytes = joined, .schedule = .uneven, .fail_at = null };
        var sink: fixture.Output = .{ .expected = output, .schedule = .uneven, .fail_at = null };
        const options: Decoder.Options = .{ .input_offset = fixture.input_offset, .output_offset = fixture.output_offset };
        var decoder = if (verified)
            try Decoder.initVerified(options, &short_history, &page, stage)
        else
            try Decoder.init(options, &short_history, &page);
        defer decoder.deinit();
        const source = input.source();
        const first_result = try decoder.pump(source, sink.sink());
        if (first_result.input_read != first.len or sink.written != head.len or input.delivered <= first.len)
            return error.SourceLargeWindowFirstStream;
        try decoder.nextStreamWithHistory(.{ .decode = decode, .allow_trailing_data = true }, history);
        if (decoder.snapshot().buffered_input != input.delivered - first.len or decoder.decodeSnapshot().total_compressed != first.len)
            return error.SourceLargeWindowHandoff;

        const far = try decoder.pump(source, sink.sink());
        if (far.input_read != wire.len or far.next_input_offset != fixture.input_offset + first.len + wire.len or
            far.output_written != plain.len or far.next_output_offset != fixture.output_offset + head.len + plain.len)
            return error.SourceLargeWindowBoundary;
        try decoder.nextStreamWithHistory(.{}, history[0..tail.len]);
        const done = try decoder.pump(source, sink.sink());
        const snapshot = decoder.decodeSnapshot();
        if (done.input_read != last.len or done.next_input_offset != fixture.input_offset + joined.len or
            done.output_written != tail.len or done.next_output_offset != fixture.output_offset + output.len or
            snapshot.frame_count != 3 or snapshot.total_compressed != joined.len or snapshot.total_output != output.len or
            input.delivered != joined.len or sink.written != output.len)
            return error.SourceLargeWindowBoundary;
    }
}

fn digest(bytes: []const u8) [64]u8 {
    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}
