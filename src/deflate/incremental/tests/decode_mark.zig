//! Bit and output coordinates of pending incremental DEFLATE payload units.
const t = @import("std").testing;
const h = @import("step_borrows/helpers.zig");
const wide = @import("wide_decode/helpers.zig");
const wire = @import("wide_decode/wire.zig");

const Mark = h.deflate.DecodeMark;
const Position = h.deflate.BlockBoundaryPosition;
const Count = wide.Count;

// zlib-ng 1.3.2, raw level 6, Z_FIXED, 900 bytes of repeating "abc".
// inflateMark reports the first match at bit 35, 13 bits wide, with 3/8
// bytes copied when the caller has room for 7/12 bytes of plaintext.
const fixed = "\x4b\x4c\x4a\x4e\x1c\x45\xa3\x68\x14\x0d\x1c\x02\x00";
const fixed_plain = "abc" ** 300;
const stored = "\x01\x06\x00\xf9\xffabcdef";

fn position(byte: Count, bit: u3, decoded: Count) Position {
    return .{ .compressed_byte_offset = byte, .compressed_bit_offset = bit, .decoded_offset = decoded };
}

fn symbol(start: Position, bits_read: u7, emitted: usize) Mark {
    return .{ .symbol = .{ .start = start, .bits_read = bits_read, .emitted = emitted } };
}

fn expectMark(decoder: anytype, expected: ?Mark) !void {
    try t.expectEqualDeep(expected, decoder.decodeMark());
}

test "Deflate decode mark locates a queued literal and the oracle fixed match" {
    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try h.Raw.initWithHistory(.{ .track_symbol_positions = true }, &history);
    var output: [fixed_plain.len]u8 = undefined;
    try expectMark(&decoder, null);

    const header = try decoder.stepToBlockHeaderEnd(fixed, &output);
    try t.expect(decoder.atBlockHeaderEnd());
    try expectMark(&decoder, null);
    var read = header.progress.input_read;

    const literal = try decoder.step(fixed[read..], output[0..1]);
    try t.expectEqual(.need_output, literal.status);
    try t.expectEqual(@as(usize, 1), literal.progress.output_written);
    try expectMark(&decoder, symbol(position(1, 3, 1), 8, 0));
    read += literal.progress.input_read;

    const first = try decoder.step(fixed[read..], output[1..7]);
    try t.expectEqual(.need_output, first.status);
    try t.expectEqual(@as(usize, 6), first.progress.output_written);
    try expectMark(&decoder, symbol(position(4, 3, 4), 13, 3));
    read += first.progress.input_read;

    const second = try decoder.step(&.{}, output[7..12]);
    try t.expectEqual(.need_output, second.status);
    try t.expectEqual(@as(usize, 5), second.progress.output_written);
    try expectMark(&decoder, symbol(position(4, 3, 4), 13, 8));

    try h.drain(&decoder, fixed[read..], output[12..]);
    try t.expectEqualSlices(u8, fixed_plain, &output);
    try expectMark(&decoder, null);
    try decoder.finish();
    try expectMark(&decoder, null);
}

noinline fn storedMarks(comptime Decoder: type) !void {
    var history: [if (Decoder == h.Stored) 0 else Decoder.required_history_len]u8 = undefined;
    const opts: Decoder.Options = .{ .track_symbol_positions = true };
    var decoder = if (Decoder == h.Stored) Decoder.initWithOptions(opts) else try Decoder.initWithHistory(opts, &history);
    var output: [6]u8 = undefined;
    try expectMark(&decoder, null);

    const split = try decoder.stepToBlockHeaderEnd(stored[0..4], &output);
    try t.expectEqual(.need_input, split.status);
    try t.expectEqual(@as(usize, 4), split.progress.input_read);
    try expectMark(&decoder, null);
    const header = try decoder.stepToBlockHeaderEnd(stored[4..], &output);
    try t.expectEqual(@as(usize, 1), header.progress.input_read);
    try t.expect(decoder.atBlockHeaderEnd());
    try expectMark(&decoder, .{ .stored = .{ .next = position(5, 0, 0), .remaining = 6 } });

    const prefix = try decoder.step(stored[5..], output[0..2]);
    try t.expectEqual(.need_output, prefix.status);
    try t.expectEqual(@as(usize, 2), prefix.progress.input_read);
    try t.expectEqual(@as(usize, 2), prefix.progress.output_written);
    try expectMark(&decoder, .{ .stored = .{ .next = position(7, 0, 2), .remaining = 4 } });
    const waiting = try decoder.step(&.{}, output[2..]);
    try t.expectEqual(.need_input, waiting.status);
    try expectMark(&decoder, .{ .stored = .{ .next = position(7, 0, 2), .remaining = 4 } });

    try h.drain(&decoder, stored[7..], output[2..]);
    try t.expectEqualSlices(u8, "abcdef", &output);
    try expectMark(&decoder, null);
}

test "Deflate decode mark reports the next stored byte after validated LEN and NLEN" {
    try storedMarks(h.Stored);
    try storedMarks(h.Raw);
    try storedMarks(h.Raw64);
}

noinline fn wrappedMarks(comptime Decoder: type, comptime Wrapper: type) !void {
    const wrapped = h.wrap(Wrapper, fixed, fixed_plain);
    const payload_end = wrapped.prefix + fixed.len;
    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try Decoder.init(.{ .track_symbol_positions = true, .allow_concatenated = true }, &history);
    var output: [fixed_plain.len]u8 = undefined;
    try expectMark(&decoder, null);

    for (0..2) |member| {
        _ = try decoder.step(wrapped.slice()[0..1], &.{});
        try expectMark(&decoder, null);
        _ = try decoder.step(wrapped.slice()[1..wrapped.prefix], &.{});
        try expectMark(&decoder, null);

        const match = try decoder.step(wrapped.slice()[wrapped.prefix..], output[0..7]);
        try t.expectEqual(.need_output, match.status);
        try t.expectEqual(@as(usize, 7), match.progress.output_written);
        try expectMark(&decoder, symbol(position(member * wrapped.len + wrapped.prefix + 4, 3, member * fixed_plain.len + 4), 13, 3));

        const read = wrapped.prefix + match.progress.input_read;
        const footer = try decoder.step(wrapped.slice()[read .. payload_end + 1], output[7..]);
        try t.expectEqual(.need_input, footer.status);
        try t.expectEqual(@as(usize, fixed_plain.len - 7), footer.progress.output_written);
        try t.expectEqualSlices(u8, fixed_plain, &output);
        try expectMark(&decoder, null);
        _ = try decoder.step(wrapped.slice()[payload_end + 1 ..], &.{});
        try t.expectEqual(@as(?Count, (member + 1) * wrapped.len), decoder.memberEndOffset());
        try expectMark(&decoder, null);
    }

    try decoder.finish();
    try expectMark(&decoder, null);
}

test "Deflate decode mark reports absolute coordinates across wrapped members" {
    try wrappedMarks(h.Zlib, h.Zlib);
    try wrappedMarks(h.Gzip, h.Gzip);
    try wrappedMarks(h.Auto, h.Zlib);
    try wrappedMarks(h.Auto, h.Gzip);
}

test "Deflate decode mark translates the next stored byte in an auto-detected gzip member" {
    const wrapped = h.wrap(h.Gzip, stored, "abcdef");
    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try h.Auto.init(.{ .track_symbol_positions = true }, &history);
    var output: [6]u8 = undefined;
    const copy = try decoder.step(wrapped.slice(), output[0..2]);
    try t.expectEqual(.need_output, copy.status);
    try expectMark(&decoder, .{ .stored = .{ .next = position(wrapped.prefix + 7, 0, 2), .remaining = 4 } });
    try h.drain(&decoder, wrapped.slice()[copy.progress.input_read..], output[2..]);
    try t.expectEqualSlices(u8, "abcdef", &output);
    try expectMark(&decoder, null);
}

// BFINAL/BTYPE, the three counts, twelve 3-bit code lengths, and 316
// two-bit length symbols, followed by 5000 eight-bit literals.
const dynamic_header_end = 3 + 14 + 12 * 3 + 316 * 2;
const dynamic_match_start = dynamic_header_end + 5000 * 8;

test "Deflate decode mark resumes a byte-fragmented dynamic match" {
    const payload = try wire.dynamicMatch(false);
    defer t.allocator.free(payload);
    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try h.Raw.initWithHistory(.{ .track_symbol_positions = true }, &history);
    var output: [wire.dynamic_output_len]u8 = undefined;

    for (0..dynamic_header_end / 8) |i| {
        const header = try decoder.step(payload[i..][0..1], &output);
        try t.expectEqual(.need_input, header.status);
        try t.expectEqual(@as(usize, 0), header.progress.output_written);
        try expectMark(&decoder, null);
    }

    const start_byte = dynamic_match_start / 8;
    const literals = try decoder.step(payload[dynamic_header_end / 8 .. start_byte], &output);
    try t.expectEqual(.need_input, literals.status);
    try t.expectEqual(@as(usize, 4999), literals.progress.output_written);

    const length = try decoder.step(payload[start_byte..][0..1], output[4999..]);
    try t.expectEqual(.need_input, length.status);
    try t.expectEqual(@as(usize, 1), length.progress.output_written);
    const start = position(start_byte, dynamic_match_start % 8, 5000);
    try expectMark(&decoder, symbol(start, 0, 0));

    const distance = try decoder.step(payload[start_byte + 1 ..][0..1], output[5000..]);
    try t.expectEqual(.need_input, distance.status);
    try t.expectEqual(@as(usize, 0), distance.progress.output_written);
    try expectMark(&decoder, symbol(start, 9, 0));

    const copy = try decoder.step(payload[start_byte + 2 ..][0..1], output[5000..5002]);
    try t.expectEqual(.need_output, copy.status);
    try t.expectEqual(@as(usize, 2), copy.progress.output_written);
    try expectMark(&decoder, symbol(start, 13, 2));
    try h.drain(&decoder, payload[start_byte + 3 ..], output[5002..]);
    try t.expectEqualSlices(u8, &([_]u8{'x'} ** output.len), &output);
    try expectMark(&decoder, null);
}

test "Deflate decode mark follows Deflate64 length and distance fields across input fragments" {
    const payload = try wire.extended64();
    defer t.allocator.free(payload);
    var history: [h.Raw64.required_history_len]u8 = undefined;
    var decoder = try h.Raw64.initWithHistory(.{ .track_symbol_positions = true }, &history);
    try wide.liftRaw(&decoder, history.len);
    var output: [1030]u8 = undefined;

    // The first match consumes eight length bits, 16 extra bits and five
    // distance bits after the three-bit block header. The next match begins
    // at byte four and uses seven length bits, five distance and 14 extra.
    const compressed = history.len * wide.prefix.len;
    const length_code = try decoder.step(payload[0..2], &output);
    try t.expectEqual(.need_input, length_code.status);
    try t.expectEqual(@as(usize, 0), length_code.progress.output_written);
    try expectMark(&decoder, symbol(position(compressed, 3, history.len), 8, 0));
    const length_extra = try decoder.step(payload[2..3], &output);
    try t.expectEqual(.need_input, length_extra.status);
    try t.expectEqual(@as(usize, 0), length_extra.progress.output_written);
    try expectMark(&decoder, symbol(position(compressed, 3, history.len), 8, 0));

    const start = position(compressed + 4, 0, history.len + 1027);
    const distance_prefix = try decoder.step(payload[3..5], output[0..1027]);
    try t.expectEqual(.need_input, distance_prefix.status);
    try t.expectEqual(@as(usize, 1027), distance_prefix.progress.output_written);
    try expectMark(&decoder, symbol(start, 8, 0));

    for (5..7) |i| {
        const extra = try decoder.step(payload[i..][0..1], output[1027..]);
        try t.expectEqual(.need_input, extra.status);
        try t.expectEqual(@as(usize, 0), extra.progress.output_written);
        try expectMark(&decoder, symbol(start, 12, 0));
    }

    const copy = try decoder.step(payload[7..], output[1027..1028]);
    try t.expectEqual(.need_output, copy.status);
    try t.expectEqual(@as(usize, 1), copy.progress.output_written);
    try expectMark(&decoder, symbol(start, 26, 1));
    try h.drain(&decoder, payload[7 + copy.progress.input_read ..], output[1028..]);
    try t.expectEqualSlices(u8, &([_]u8{'x'} ** output.len), &output);
    try expectMark(&decoder, null);
}

test "Deflate decode mark retains wide absolute coordinates past 4 GiB" {
    var history: [h.Raw.required_history_len]u8 = undefined;
    const blocks = wide.boundary - 2;
    const compressed = blocks * wide.prefix.len;
    var output: [fixed_plain.len]u8 = undefined;

    var raw = try h.Raw.initWithHistory(.{ .track_symbol_positions = true }, &history);
    try wide.liftRaw(&raw, blocks);
    try expectMark(&raw, null);
    const raw_match = try wide.step(&raw, fixed, output[0..7]);
    try t.expectEqual(.need_output, raw_match.status);
    try expectMark(&raw, symbol(position(compressed + 4, 3, blocks + 4), 13, 3));
    try h.drain(&raw, fixed[raw_match.progress.input_read..], output[7..]);
    try t.expectEqualSlices(u8, fixed_plain, &output);

    var gzip = try h.Gzip.init(.{ .track_symbol_positions = true }, &history);
    try wide.liftWrapper(&gzip, true, blocks);
    const payload = fixed ++ wide.footer(true, blocks, fixed_plain);
    const gzip_match = try wide.step(&gzip, payload, output[0..7]);
    try t.expectEqual(.need_output, gzip_match.status);
    try expectMark(&gzip, symbol(position(compressed + wide.gzip_header.len + 4, 3, blocks + 4), 13, 3));
    try h.drain(&gzip, payload[gzip_match.progress.input_read..], output[7..]);
    try t.expectEqualSlices(u8, fixed_plain, &output);
    try expectMark(&gzip, null);
}

test "Deflate decode mark selects compact tracking with an attached semantic workspace" {
    const payload = try wire.dynamicMatch(false);
    defer t.allocator.free(payload);
    const history = try t.allocator.alloc(u8, h.Raw.recommended_history_len);
    defer t.allocator.free(history);
    const workspace = try t.allocator.create(h.Raw.SemanticWorkspace);
    defer t.allocator.destroy(workspace);
    var output: [wire.dynamic_output_len]u8 = undefined;

    for ([_]bool{ true, false }) |tracking| {
        var decoder = try h.Raw.initWithHistory(.{ .track_symbol_positions = tracking }, history);
        try decoder.attachSemanticWorkspace(workspace);
        const partial = try decoder.step(payload, output[0..5003]);
        try t.expectEqual(.need_output, partial.status);
        try t.expectEqual(@as(usize, 5003), partial.progress.output_written);
        const start = position(dynamic_match_start / 8, dynamic_match_start % 8, 5000);
        try expectMark(&decoder, if (tracking) symbol(start, 13, 3) else null);
        try t.expectEqual(!tracking, decoder.semanticBlocksStarted() != 0);
        try h.drain(&decoder, payload[partial.progress.input_read..], output[5003..]);
        try t.expectEqualSlices(u8, &([_]u8{'x'} ** output.len), &output);
        try expectMark(&decoder, null);
    }
}

test "Deflate decode mark clears after errors and resets and is opt-in by default" {
    const bad_match = try wire.fixedMatch();
    defer t.allocator.free(bad_match);
    var history: [h.Raw.required_history_len]u8 = undefined;
    var output: [7]u8 = undefined;
    var decoder = try h.Raw.initWithHistory(.{ .track_symbol_positions = true }, &history);

    _ = try decoder.step(bad_match[0..1], &output);
    try t.expect(decoder.decodeMark() != null);
    try t.expectError(error.InvalidMatch, decoder.step(bad_match[1..], &output));
    try expectMark(&decoder, null);
    decoder.reset();
    try expectMark(&decoder, null);
    _ = try decoder.step(fixed, &output);
    try expectMark(&decoder, symbol(position(4, 3, 4), 13, 3));
    try t.expectError(error.TruncatedFrame, decoder.finish());
    try expectMark(&decoder, null);
    decoder.reset();
    try expectMark(&decoder, null);
    _ = try decoder.step(fixed, &output);
    try expectMark(&decoder, symbol(position(4, 3, 4), 13, 3));

    decoder = try h.Raw.initWithHistory(.{}, &history);
    _ = try decoder.step(fixed[0..6], &output);
    try expectMark(&decoder, null);
    var stored_only = h.Stored.init();
    _ = try stored_only.step(stored, output[0..2]);
    try expectMark(&stored_only, null);
}
