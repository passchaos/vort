//! Exact pre-payload stops for incremental Deflate decoders.
const std = @import("std");
const core = @import("../../../core.zig");
const malformed = @import("../../dynamic/tests/wire.zig");
const h = @import("step_borrows/helpers.zig");
const wide = @import("wide_decode/helpers.zig");
const dynamic = @import("wide_decode/wire.zig");
const t = std.testing;
const Position = h.deflate.BlockBoundaryPosition;

const sentinel = 0xa5;
const empty_stored = "\x00\x00\x00\xff\xff";
const final_empty_stored = "\x01\x00\x00\xff\xff";
const bad_stored = "\x01\x00\x00\xff\xfe";

// libz 1.2.11, raw level 6, Z_FIXED: 'A', Z_BLOCK, then 'B', Z_FINISH.
// First payload starts at bit 3. The next header ends at bit 3 + 8 + 7 + 3.
const fixed = "\x72\x04\xcc\x09\x00";
const fixed_plain = "AB";
const fixed_next_byte = 2;
const fixed_next_bit = 5;

// BFINAL/BTYPE, the three counts, twelve 3-bit code lengths, and 316
// length symbols at two bits each in wide_decode/wire.zig.
const dynamic_header_bits = 3 + 14 + 12 * 3 + 316 * 2;
const dynamic_header_bytes = (dynamic_header_bits + 7) / 8;

fn position(byte: core.StreamCount, bit: u3, decoded: core.StreamCount) Position {
    return .{ .compressed_byte_offset = byte, .compressed_bit_offset = bit, .decoded_offset = decoded };
}

fn expectPosition(decoder: anytype, expected: ?Position) !void {
    try t.expectEqual(expected, decoder.blockHeaderEndPosition());
    try t.expectEqual(expected != null, decoder.atBlockHeaderEnd());
}

fn expectStep(result: core.StepResult, status: core.StepResult.Status, read: usize, written: usize) !void {
    try t.expectEqual(status, result.status);
    try t.expect(!result.block_boundary);
    try t.expectEqual(read, result.progress.input_read);
    try t.expectEqual(written, result.progress.output_written);
}

fn expectPause(result: core.StepResult, written: usize) !void {
    try expectStep(result, .need_input, result.progress.input_read, written);
}

noinline fn storedHeaders(comptime Decoder: type) !void {
    const middle = h.stored[0..8];
    const wire = empty_stored ++ middle ++ final_empty_stored;
    const middle_payload = empty_stored.len + 5;
    var history: [32 * 1024]u8 = undefined;
    var decoder = try h.init(Decoder, &history);
    var output: [3]u8 = @splat(sentinel);
    try expectPosition(&decoder, null);

    try expectStep(try decoder.stepToBlockHeaderEnd(wire[0..1], &output), .need_input, 1, 0);
    try t.expect(decoder.atSyncPoint());
    try expectPosition(&decoder, null);
    try expectStep(try decoder.stepToBlockHeaderEnd(wire[1..4], &output), .need_input, 3, 0);
    try expectPosition(&decoder, null);
    try expectStep(try decoder.stepToBlockHeaderEnd(wire[4..], &output), .need_input, 1, 0);
    try t.expect(!decoder.atSyncPoint());
    try expectPosition(&decoder, position(empty_stored.len, 0, 0));

    try expectStep(try decoder.stepToBlockHeaderEnd(wire[empty_stored.len..], &.{}), .need_input, 5, 0);
    try expectPosition(&decoder, position(middle_payload, 0, 0));
    try expectStep(try decoder.stepToBlockHeaderEnd(wire[middle_payload..], &.{}), .need_output, 0, 0);
    try expectPosition(&decoder, null);
    try t.expectEqualSlices(u8, &.{ sentinel, sentinel, sentinel }, &output);

    try expectStep(try decoder.stepToBlockHeaderEnd(wire[middle_payload..], output[0..1]), .need_output, 1, 1);
    try expectPosition(&decoder, null);
    try expectStep(try decoder.stepToBlockHeaderEnd(wire[middle_payload + 1 ..], output[1..]), .need_input, 2 + final_empty_stored.len, 2);
    try expectPosition(&decoder, position(wire.len, 0, output.len));
    try t.expectEqualStrings("abc", &output);

    try expectStep(try decoder.stepToBlockHeaderEnd(&.{}, &.{}), .done, 0, 0);
    try expectPosition(&decoder, null);
    try decoder.finish();
    try expectPosition(&decoder, null);
}

test "Deflate incremental block header end distinguishes stored lengths from empty and nonempty payloads" {
    try storedHeaders(h.Raw);
    try storedHeaders(h.Stored);
}

noinline fn fixedHeaders(comptime Decoder: type) !void {
    var history: [Decoder.required_history_len]u8 = undefined;
    var decoder = try h.init(Decoder, &history);
    var output: [fixed_plain.len + 1]u8 = @splat(sentinel);

    try expectStep(try decoder.stepToBlockHeaderEnd(fixed, &output), .need_input, 1, 0);
    try expectPosition(&decoder, position(0, 3, 0));
    try t.expectEqualSlices(u8, &.{ sentinel, sentinel, sentinel }, &output);
    const second = try decoder.stepToBlockHeaderEnd(fixed[1..], &output);
    try expectPause(second, 1);
    try expectPosition(&decoder, position(fixed_next_byte, fixed_next_bit, 1));
    try t.expectEqualSlices(u8, &.{ 'A', sentinel, sentinel }, &output);

    const remaining = fixed[1 + second.progress.input_read ..];
    try expectStep(try decoder.step(remaining, output[1..]), .done, remaining.len, 1);
    try expectPosition(&decoder, null);
    try t.expectEqualSlices(u8, fixed_plain, output[0..fixed_plain.len]);

    decoder.reset();
    try expectStep(try decoder.step(fixed[0..1], &output), .need_input, 1, 0);
    try expectPosition(&decoder, null);
    try expectPause(try decoder.stepToBlockHeaderEnd(fixed[1..], &output), 1);
    try expectPosition(&decoder, position(fixed_next_byte, fixed_next_bit, 1));
    decoder.reset();
    try expectPosition(&decoder, null);
    try expectStep(try decoder.stepToBlockHeaderEnd(fixed, &.{}), .need_input, 1, 0);
    try t.expectError(error.TruncatedFrame, decoder.finish());
    try expectPosition(&decoder, null);
}

test "Deflate incremental block header end resumes non-byte-aligned fixed blocks" {
    try fixedHeaders(h.Raw);
    try fixedHeaders(h.Raw64);
}

noinline fn fragmentedDynamic(comptime Decoder: type) !void {
    const wire = try dynamic.dynamicMatch(Decoder == h.Raw64);
    defer t.allocator.free(wire);
    var history: [Decoder.required_history_len]u8 = undefined;
    var decoder = try h.init(Decoder, &history);
    var output: [dynamic.dynamic_output_len]u8 = @splat(sentinel);

    for (0..dynamic_header_bytes) |i| {
        try expectStep(try decoder.stepToBlockHeaderEnd(wire[i..][0..1], &output), .need_input, 1, 0);
        try expectPosition(&decoder, if (i + 1 == dynamic_header_bytes)
            position(dynamic_header_bits / 8, dynamic_header_bits % 8, 0)
        else
            null);
    }
    try t.expectEqualSlices(u8, &([_]u8{sentinel} ** output.len), &output);

    const blocked = try decoder.stepToBlockHeaderEnd(wire[dynamic_header_bytes..], &.{});
    try expectStep(blocked, .need_output, blocked.progress.input_read, 0);
    try expectPosition(&decoder, null);
    try h.drain(&decoder, wire[dynamic_header_bytes + blocked.progress.input_read ..], &output);
    try t.expectEqualSlices(u8, &([_]u8{'x'} ** output.len), &output);
    try decoder.finish();
    try expectPosition(&decoder, null);
}

test "Deflate incremental block header end validates a byte-fragmented dynamic header before output" {
    try fragmentedDynamic(h.Raw);
    try fragmentedDynamic(h.Raw64);
}

noinline fn semanticHeaders(comptime Decoder: type) !void {
    const payload = try dynamic.dynamicThenFixed();
    defer t.allocator.free(payload);
    const decoded = "x" ** dynamic.dynamic_output_len ++ "yyyy";
    const wrapper_len = if (Decoder == h.Raw) 0 else if (Decoder == h.Zlib) wide.zlib_header.len else wide.gzip_header.len;
    const wire = if (Decoder == h.Raw) payload else try malformed.wrap(if (Decoder == h.Zlib) .zlib else .gzip, payload, decoded, "");
    defer if (Decoder != h.Raw) t.allocator.free(wire);
    const history = try t.allocator.alloc(u8, h.Raw.recommended_history_len);
    defer t.allocator.free(history);
    const workspace = try t.allocator.create(h.Raw.SemanticWorkspace);
    defer t.allocator.destroy(workspace);
    var decoder = try h.init(Decoder, history);
    try h.raw(&decoder).attachSemanticWorkspace(workspace);

    const next_header_bits = dynamic_header_bits + 5000 * 8 + 9 + 4 + 8 + 9 + 3;
    const dynamic_written = dynamic.dynamic_output_len + 1;
    var output: [decoded.len]u8 = @splat(sentinel);
    var read: usize = wrapper_len + dynamic_header_bytes;
    try expectStep(try decoder.stepToBlockHeaderEnd(wire, &output), .need_input, read, 0);
    try expectPosition(&decoder, position(wrapper_len + dynamic_header_bits / 8, dynamic_header_bits % 8, 0));
    try t.expectEqual(@as(core.StreamCount, 0), h.raw(&decoder).semanticBlocksStarted());

    var written: usize = 0;
    for (0..8) |_| {
        const result = try decoder.stepToBlockHeaderEnd(wire[read..], output[written..]);
        read += result.progress.input_read;
        written += result.progress.output_written;
        try t.expect(!result.block_boundary);
        if (decoder.atBlockHeaderEnd()) {
            try t.expectEqual(.need_input, result.status);
            break;
        }
        try t.expect(result.status != .done);
        try t.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    } else return error.TestUnexpectedResult;

    try expectPosition(&decoder, position(wrapper_len + next_header_bits / 8, next_header_bits % 8, dynamic_written));
    try t.expectEqual(dynamic_written, written);
    try t.expectEqual(@as(core.StreamCount, 1), h.raw(&decoder).semanticBlocksCompleted());
    try t.expectEqualSlices(u8, &.{ sentinel, sentinel, sentinel }, output[written..]);
    try h.drain(&decoder, wire[read..], output[written..]);
    try expectPosition(&decoder, null);
    try t.expectEqualSlices(u8, decoded, &output);
    try decoder.finish();
}

test "Deflate incremental block header end resumes semantic decoding across the next fixed header" {
    try semanticHeaders(h.Raw);
    try semanticHeaders(h.Zlib);
    try semanticHeaders(h.Gzip);
}

test "Deflate incremental block header end rejects malformed stored and dynamic headers" {
    inline for (.{ h.Raw, h.Stored }) |Decoder| {
        var history: [32 * 1024]u8 = undefined;
        var decoder = try h.init(Decoder, &history);
        var output = [_]u8{sentinel};
        try expectStep(try decoder.stepToBlockHeaderEnd(empty_stored, &output), .need_input, empty_stored.len, 0);
        try expectPosition(&decoder, position(empty_stored.len, 0, 0));
        try t.expectError(error.StoredLengthMismatch, decoder.stepToBlockHeaderEnd(bad_stored, &output));
        try expectPosition(&decoder, null);
        try t.expectEqualSlices(u8, &.{sentinel}, &output);
    }

    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try h.init(h.Raw, &history);
    for ([_]malformed.Kind{ .oversubscribed_codes, .missing_eob }) |kind| {
        decoder.reset();
        const invalid = try malformed.make(kind);
        defer t.allocator.free(invalid);
        var output = [_]u8{sentinel};
        try expectStep(try decoder.stepToBlockHeaderEnd(empty_stored, &output), .need_input, empty_stored.len, 0);
        try t.expectError(error.InvalidDynamicBlockHeader, decoder.stepToBlockHeaderEnd(invalid, &output));
        try expectPosition(&decoder, null);
        try t.expectEqualSlices(u8, &.{sentinel}, &output);
    }
}

noinline fn concatenatedHeaders(comptime Decoder: type, comptime Wrapper: type) !void {
    const member = h.wrap(Wrapper, fixed, fixed_plain);
    const wire = try std.mem.concat(t.allocator, u8, &.{ member.slice(), member.slice() });
    defer t.allocator.free(wire);
    var history: [32 * 1024]u8 = undefined;
    var decoder = try Decoder.init(.{ .allow_concatenated = true }, &history);
    var output: [2 * fixed_plain.len + 1]u8 = @splat(sentinel);

    try expectStep(try decoder.stepToBlockHeaderEnd(wire[0..1], &output), .need_input, 1, 0);
    try expectPosition(&decoder, null);
    var read: usize = 1;
    var written: usize = 0;
    for (0..2) |index| {
        const input_base = index * member.len + member.prefix;
        const output_base = index * fixed_plain.len;

        const first = try decoder.stepToBlockHeaderEnd(wire[read..], output[written..]);
        try expectPause(first, if (index == 0) 0 else 1);
        read += first.progress.input_read;
        written += first.progress.output_written;
        try t.expectEqual(input_base + 1, read);
        try t.expectEqual(output_base, written);
        try expectPosition(&decoder, position(input_base, 3, output_base));
        try t.expectEqual(@as(u8, sentinel), output[written]);

        const next = try decoder.stepToBlockHeaderEnd(wire[read..], output[written..]);
        try expectPause(next, 1);
        read += next.progress.input_read;
        written += next.progress.output_written;
        try expectPosition(&decoder, position(input_base + fixed_next_byte, fixed_next_bit, output_base + 1));
        try t.expectEqual(@as(u8, sentinel), output[written]);
    }

    try expectStep(try decoder.step(wire[read..], output[written..]), .need_input, wire.len - read, 1);
    try expectPosition(&decoder, null);
    try decoder.finish();
    try expectPosition(&decoder, null);
    try t.expectEqualStrings(fixed_plain ++ fixed_plain, output[0 .. output.len - 1]);
    try t.expectEqual(@as(u8, sentinel), output[output.len - 1]);
}

test "Deflate incremental block header end reports absolute coordinates across concatenated zlib and gzip members" {
    try concatenatedHeaders(h.Zlib, h.Zlib);
    try concatenatedHeaders(h.Auto, h.Zlib);
    try concatenatedHeaders(h.Gzip, h.Gzip);
    try concatenatedHeaders(h.Auto, h.Gzip);
}

test "Deflate incremental block header end preserves compressed and decoded coordinates past 4 GiB" {
    const blocks = wide.boundary + 1;
    const start = blocks * wide.prefix.len;
    var history: [h.Raw.required_history_len]u8 = undefined;
    var decoder = try h.init(h.Raw, &history);
    try wide.liftRaw(&decoder, blocks);
    try expectPosition(&decoder, null);
    try expectStep(try decoder.stepToBlockHeaderEnd(fixed, &.{}), .need_input, 1, 0);
    try expectPosition(&decoder, position(start, 3, blocks));

    var output: [fixed_plain.len]u8 = undefined;
    const next = try decoder.stepToBlockHeaderEnd(fixed[1..], &output);
    try expectPause(next, 1);
    try expectPosition(&decoder, position(start + fixed_next_byte, fixed_next_bit, blocks + 1));
    try h.drain(&decoder, fixed[1 + next.progress.input_read ..], output[1..]);
    try t.expectEqualStrings(fixed_plain, &output);
    try expectPosition(&decoder, null);
}

test "Deflate incremental block header end can pause when a wrapper reaches its exact compressed counter cap" {
    const maximum = std.math.maxInt(core.StreamCount);
    inline for (.{ h.Zlib, h.Gzip }) |Decoder| {
        const header: []const u8 = if (Decoder == h.Zlib) &wide.zlib_header else &wide.gzip_header;
        var history: [h.Raw.required_history_len]u8 = undefined;
        var decoder = try h.init(Decoder, &history);
        try expectStep(try decoder.step(header, &.{}), .need_input, header.len, 0);
        decoder.total_input = maximum - 1;

        var output = [_]u8{sentinel};
        try expectStep(try decoder.stepToBlockHeaderEnd(fixed, &output), .need_input, 1, 0);
        try expectPosition(&decoder, position(maximum - 1, 3, 0));
        try t.expectEqual(@as(core.StreamCount, maximum), decoder.total_input);
        try t.expectError(error.IntegerOverflow, decoder.stepToBlockHeaderEnd(fixed[1..], &output));
        try expectPosition(&decoder, null);
        try t.expectEqualSlices(u8, &.{sentinel}, &output);
    }
}

const HeaderEvents = struct {
    starts: usize = 0,
    filename_bytes: usize = 0,
    completions: usize = 0,
    completed_offset: core.StreamCount = 0,

    fn observe(context: ?*anyopaque, event: h.Gzip.HeaderEvent) void {
        const self: *HeaderEvents = @ptrCast(@alignCast(context.?));
        switch (event) {
            .start => self.starts += 1,
            .field => |field| if (field.field == .filename) {
                self.filename_bytes += field.bytes.len;
            },
            .complete => |complete| {
                self.completions += 1;
                self.completed_offset = complete.header_end_offset;
            },
        }
    }
};

noinline fn withHeaderEvents(comptime Decoder: type) !void {
    const header = "\x1f\x8b\x08\x08\x00\x00\x00\x00\x00\x03vort\x00";
    const footer = "\x07\x4c\x69\x30\x02\x00\x00\x00";
    const wire = header ++ fixed ++ footer;
    var history: [32 * 1024]u8 = undefined;
    var decoder = try h.init(Decoder, &history);
    var output: [fixed_plain.len + 1]u8 = @splat(sentinel);
    var events: HeaderEvents = .{};
    const observer: h.Gzip.HeaderObserver = .{ .context = &events, .on_event = HeaderEvents.observe };

    const split = header.len - 1;
    try expectStep(try decoder.stepToBlockHeaderEndWithHeaderEvents(wire[0..split], &output, observer), .need_input, split, 0);
    try t.expectEqual(HeaderEvents{ .starts = 1, .filename_bytes = 4 }, events);
    try expectPosition(&decoder, null);

    const first = try decoder.stepToBlockHeaderEndWithHeaderEvents(wire[split..], &output, observer);
    try expectStep(first, .need_input, 2, 0);
    try expectPosition(&decoder, position(header.len, 3, 0));
    const completed = HeaderEvents{ .starts = 1, .filename_bytes = 4, .completions = 1, .completed_offset = header.len };
    try t.expectEqual(completed, events);
    try t.expectEqualSlices(u8, &.{ sentinel, sentinel, sentinel }, &output);

    const next = try decoder.stepToBlockHeaderEndWithHeaderEvents(wire[header.len + 1 ..], &output, observer);
    try expectPause(next, 1);
    try expectPosition(&decoder, position(header.len + fixed_next_byte, fixed_next_bit, 1));
    const rest = wire[header.len + 1 + next.progress.input_read ..];
    try expectStep(try decoder.stepToBlockHeaderEndWithHeaderEvents(rest, output[1..], observer), .done, rest.len, 1);
    try expectPosition(&decoder, null);
    try t.expectEqual(completed, events);
    try t.expectEqualStrings(fixed_plain, output[0..fixed_plain.len]);
    try decoder.finish();
}

test "Deflate incremental block header end composes with fragmented gzip header events and autodetection" {
    try withHeaderEvents(h.Gzip);
    try withHeaderEvents(h.Auto);
}
