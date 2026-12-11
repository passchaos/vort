const std = @import("std");
const t = std.testing;
const allocator = t.allocator;
const core = @import("../../../core.zig");
const deflate = @import("../../../deflate.zig");
const deflate64 = @import("../../../deflate64.zig");
const dictionary_fixtures = @import("dictionary_borrows/fixtures.zig");
const semantic_fixtures = @import("rolling_semantic/fixtures.zig");
const Linear = @import("rolling_semantic/oracle.zig").Linear;

const Raw = deflate.RawDeflateIncrementalFixedLiteralDecoder;
const Fixed = deflate.RawDeflateIncrementalFixedEncoder;
const Best = deflate.RawDeflateIncrementalBestEncoder;

// Independent final fixed blocks with a length-three match at the maximum
// distance in each format, followed by the end-of-block symbol.
const match_at_32k = "\x03\xde\xff\x0f\x00";
const match_at_64k = "\x03\xfe\xff\x1f\x00";

fn fill(bytes: []u8) void {
    var state: u32 = 0x243f6a88;
    for (bytes) |*byte| {
        state = state *% 1664525 +% 1013904223;
        byte.* = @truncate(state >> 24);
    }
}

fn expectDecoded(decoder: anytype, wire: []const u8, expected: []const u8, output: []u8) !void {
    const result = try decoder.step(wire, output);
    try t.expectEqual(.done, result.status);
    try t.expectEqual(wire.len, result.progress.input_read);
    try t.expectEqual(expected.len, result.progress.output_written);
    try t.expectEqualSlices(u8, expected, output[0..result.progress.output_written]);
    try decoder.finish();
}

fn expectFreshDecoder(decoder: anytype) !void {
    const diagnostics = decoder.diagnostics();
    try t.expectEqualStrings("block_header", diagnostics.phase_name);
    try t.expectEqual(0, diagnostics.frame_input_read);
    try t.expectEqual(0, diagnostics.output_written);
    try t.expectEqualStrings("", diagnostics.last_error_name);
    try t.expectEqual(0, decoder.semanticBlocksStarted());
}

test "Deflate reset keep history retains compact preset and delivered bytes after a fault" {
    var history: [Raw.required_history_len]u8 = undefined;
    var decoder = try Raw.initWithDictionary(.{ .expected_output_len = 8 }, &history, "ABCDE");
    var output: [11]u8 = undefined;

    // The final stored block declares eight bytes and supplies only five.
    const partial = try decoder.step("\x01\x08\x00\xf7\xffFGHIJ", &output);
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(5, partial.progress.output_written);
    try t.expectEqualSlices(u8, "FGHIJ", output[0..5]);
    try t.expectError(error.TruncatedFrame, decoder.finish());

    decoder.resetKeepHistoryWithOptions(.{ .expected_output_len = 10, .max_output_len = 10 });
    try expectFreshDecoder(&decoder);
    try t.expectEqual(@as(?core.StreamCount, 10), decoder.diagnostics().expected_output_len);
    var saved: [10]u8 = undefined;
    try t.expectEqualSlices(u8, dictionary_fixtures.dictionary, try decoder.copyHistory(&saved));
    try expectDecoded(&decoder, &dictionary_fixtures.tail_match, dictionary_fixtures.dictionary, &output);

    decoder.resetKeepHistoryWithOptions(.{ .expected_output_len = 11 });
    try t.expectError(error.SizeMismatch, decoder.step(&dictionary_fixtures.tail_match, &output));
    decoder.reset();
    try t.expectEqual(0, decoder.retainedHistoryLen());
    try t.expectError(error.InvalidMatch, decoder.step(&dictionary_fixtures.tail_match, &output));
}

fn wrappedDecoder(comptime D: type, continuation: []const u8) !void {
    const window = D.required_history_len;
    const history = try allocator.alloc(u8, window);
    defer allocator.free(history);
    const payload = try allocator.alloc(u8, window + 997);
    defer allocator.free(payload);
    fill(payload);
    const first = try deflate.encodeRawStoredSplitAlloc(allocator, payload, 16001);
    defer allocator.free(first);
    const output = try allocator.alloc(u8, payload.len + 1);
    defer allocator.free(output);

    var decoder = try D.initWithHistory(.{}, history);
    try expectDecoded(&decoder, first, payload, output);
    try t.expectEqual(997, decoder.history_pos);
    decoder.resetKeepHistory();
    try expectFreshDecoder(&decoder);
    const suffix = payload[payload.len - window ..];
    try t.expectEqualSlices(u8, suffix, try decoder.copyHistory(output));
    try expectDecoded(&decoder, continuation, suffix[0..3], output);
}

test "Deflate reset keep history preserves wrapped 32 KiB and Deflate64 64 KiB windows" {
    try wrappedDecoder(Raw, match_at_32k);
    try wrappedDecoder(deflate64.IncrementalDecoder, match_at_64k);
}

fn activeSemanticDecoder(comptime D: type, fixture: semantic_fixtures.Fixture) !void {
    const window = D.required_history_len;
    var history: [D.recommended_history_len]u8 = undefined;
    var workspace: D.SemanticWorkspace = undefined;
    var decoder = try D.initWithHistory(.{}, &history);
    try decoder.attachSemanticWorkspace(&workspace);
    const body = fixture.encoded[0..fixture.body_len];
    const staged = try decoder.step(body, &.{});
    try t.expectEqual(.need_output, staged.status);
    try t.expectEqual(.fast_dynamic_block, decoder.phase);
    var read = staged.progress.input_read;
    var written: usize = 0;
    var output: [4095]u8 = undefined;
    while (written < fixture.payload.len) {
        const step = try decoder.step(body[read..], &output);
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        read += step.progress.input_read;
        const n = step.progress.output_written;
        try t.expectEqualSlices(u8, fixture.payload[written..][0..n], output[0..n]);
        written += n;
        if (written <= window or decoder.phase != .fast_dynamic_block or
            decoder.semantic_delivered == decoder.semantic_generated_end) continue;
        if (D == Raw) {
            const start = (decoder.semantic_prefix_start + decoder.semantic_delivered - window) % history.len;
            if (start + window <= history.len) continue;
        }
        break;
    }
    try t.expect(written > window and written < fixture.payload.len);
    try t.expectEqual(.fast_dynamic_block, decoder.phase);
    try t.expect(decoder.semantic_generated_end > decoder.semantic_delivered);

    decoder.resetKeepHistory();
    try expectFreshDecoder(&decoder);
    try t.expect(decoder.semantic_decoder == &workspace);
    const tail = fixture.payload[written - window .. written];
    var saved: [window]u8 = undefined;
    try t.expectEqualSlices(u8, tail, try decoder.copyHistory(&saved));
    try expectDecoded(&decoder, match_at_32k, tail[0..3], &output);
}

test "Deflate reset keep history excludes pending rolling and linear semantic output" {
    const fixture = try semantic_fixtures.multiWindow(allocator, 0);
    defer fixture.deinit(allocator);
    try activeSemanticDecoder(Raw, fixture);
    try activeSemanticDecoder(Linear, fixture);
}

fn drain(encoder: anytype, status: core.StepResult.Status, wire: *std.ArrayList(u8)) !void {
    var scratch: [37]u8 = undefined;
    while (true) {
        const result = try encoder.step("", &scratch);
        try wire.appendSlice(allocator, scratch[0..result.progress.output_written]);
        if (result.status == status) return;
        try t.expectEqual(.need_output, result.status);
        try t.expect(result.progress.output_written != 0);
    }
}

fn encodeStream(encoder: anytype, input: []const u8) ![]u8 {
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    var scratch: [37]u8 = undefined;
    var read: usize = 0;
    while (read < input.len) {
        const step = try encoder.step(input[read..], &scratch);
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        read += step.progress.input_read;
        try wire.appendSlice(allocator, scratch[0..step.progress.output_written]);
    }
    encoder.finish();
    try drain(encoder, .done, &wire);
    return wire.toOwnedSlice(allocator);
}

fn expectFreshEncoder(encoder: anytype) !void {
    const state = encoder.snapshot();
    try t.expectEqual(0, state.input_read);
    try t.expectEqual(0, state.output_written);
    try t.expectEqual(0, state.buffered_input);
    try t.expectEqual(0, state.pending_output);
    try t.expectEqual(0, state.pending_bits);
    try t.expect(!state.flushing and !state.finishing and !state.done);
}

fn pairedStreams(comptime E: type, comptime D: type) !void {
    var old: [383]u8 = undefined;
    fill(&old);
    const next = old[0..97];
    var encoder = E.initExactSize(allocator, .{ .block_len = 512 }, old.len);
    defer encoder.deinit();
    const old_wire = try encodeStream(&encoder, &old);
    defer allocator.free(old_wire);
    var history: [D.required_history_len]u8 = undefined;
    var decoder = try D.initWithHistory(.{}, &history);
    var output: [old.len + 1]u8 = undefined;
    try expectDecoded(&decoder, old_wire, &old, &output);

    encoder.resetKeepHistoryWithOptions(.{ .block_len = 89, .max_input_len = next.len + 1 }, next.len);
    try expectFreshEncoder(&encoder);
    try t.expectError(error.SizeMismatch, encoder.step(old[0 .. next.len + 1], &.{}));
    encoder.resetKeepHistory();
    decoder.resetKeepHistory();
    const dependent = try encodeStream(&encoder, next);
    defer allocator.free(dependent);
    try expectDecoded(&decoder, dependent, next, &output);

    decoder.reset();
    try t.expectError(error.InvalidMatch, decoder.step(dependent, &output));
    encoder.reset();
    decoder.reset();
    const independent = try encodeStream(&encoder, next);
    defer allocator.free(independent);
    try expectDecoded(&decoder, independent, next, &output);
}

test "Deflate reset keep history pairs fixed best and Deflate64 streams with new input pledges" {
    try pairedStreams(Fixed, Raw);
    try pairedStreams(Best, Raw);
    try pairedStreams(deflate64.IncrementalEncoder, deflate64.IncrementalDecoder);
}

fn abandonedData(comptime E: type, comptime D: type) !void {
    var old: [383]u8 = undefined;
    fill(&old);
    const next = old[0..97];
    var encoder = E.initExactSize(allocator, .{ .block_len = 512 }, old.len);
    defer encoder.deinit();
    const buffered = try encoder.step(&old, &.{});
    try t.expectEqual(.need_input, buffered.status);
    try t.expectEqual(old.len, buffered.progress.input_read);
    encoder.finish();
    const pending = try encoder.step("", &.{});
    try t.expectEqual(.need_output, pending.status);
    try t.expect(encoder.snapshot().pending_output != 0);

    // The first block was encoded but its wire is still queued. The second
    // accepted prefix is smaller than the block target and remains plaintext.
    encoder.resetKeepHistoryWithOptions(.{ .block_len = 512 }, null);
    try expectFreshEncoder(&encoder);
    const abandoned = try encoder.step(next, &.{});
    try t.expectEqual(.need_input, abandoned.status);
    try t.expectEqual(next.len, abandoned.progress.input_read);
    try t.expectEqual(next.len, encoder.snapshot().buffered_input);
    encoder.resetKeepHistory();
    try expectFreshEncoder(&encoder);

    const wire = try encodeStream(&encoder, next);
    defer allocator.free(wire);
    var history: [D.required_history_len]u8 = undefined;
    var output: [next.len + 1]u8 = undefined;
    var decoder = try D.initWithDictionary(.{}, &history, &old);
    try expectDecoded(&decoder, wire, next, &output);
    decoder.reset();
    try t.expectError(error.InvalidMatch, decoder.step(wire, &output));
}

test "Deflate reset keep history drops queued wire and unencoded plaintext" {
    try abandonedData(Fixed, Raw);
    try abandonedData(Best, Raw);
    try abandonedData(deflate64.IncrementalEncoder, deflate64.IncrementalDecoder);
}

fn fullFlushIsolation(comptime E: type, comptime D: type) !void {
    var prefix: [383]u8 = undefined;
    fill(&prefix);
    const next = prefix[0..97];
    const has_preset = E != deflate64.IncrementalEncoder;
    var encoder = if (has_preset)
        E.initWithDictionary(allocator, .{ .block_len = 512 }, &prefix)
    else
        E.initWithOptions(allocator, .{ .block_len = 512 });
    defer encoder.deinit();
    var history: [D.required_history_len]u8 = undefined;
    var output: [next.len + 1]u8 = undefined;
    var decoder = try D.initWithHistory(.{}, &history);
    if (has_preset) {
        encoder.resetKeepHistory();
        const wire = try encodeStream(&encoder, next);
        defer allocator.free(wire);
        try t.expectError(error.InvalidMatch, decoder.step(wire, &output));
        decoder.reset();
        try decoder.seedDictionary(&prefix);
        try expectDecoded(&decoder, wire, next, &output);
        encoder.reset();
        decoder.reset();
    }

    const buffered = try encoder.step(&prefix, &.{});
    try t.expectEqual(prefix.len, buffered.progress.input_read);
    encoder.fullFlush();
    var flushed: std.ArrayList(u8) = .empty;
    defer flushed.deinit(allocator);
    try drain(&encoder, .need_input, &flushed);
    try t.expect(flushed.items.len != 0);
    encoder.resetKeepHistory();
    const independent = try encodeStream(&encoder, next);
    defer allocator.free(independent);
    try expectDecoded(&decoder, independent, next, &output);
}

test "Deflate reset keep history preserves deferred presets and honors completed full flushes" {
    try fullFlushIsolation(Fixed, Raw);
    try fullFlushIsolation(Best, Raw);
    try fullFlushIsolation(deflate64.IncrementalEncoder, deflate64.IncrementalDecoder);
}
