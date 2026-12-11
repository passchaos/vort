//! Mixed RAW and serialized prefix ordering, including Large Window input.
const std = @import("std");
const br = @import("../../br.zig");
const fixture = @import("../decode/tests/fixtures.zig");
const shared = @import("../shared_dictionary.zig");
const t = std.testing;

// The frozen compound copy command with the WBITS prefix replaced by a
// 25-bit Large Window declaration. libbrotli decodes the whole copy.
const wide = [_]u8{ 0x11, 0x59, 0x54, 0x00, 0xe0, 0x97, 0x00, 0x08, 0x62, 0xa2, 0x04, 0x00 };
const plain = fixture.raw_plain;
const first = plain[0..13];
const last = plain[13..];
const first_container = [_]u8{ 0x91, 0, first.len } ++ first.* ++ [_]u8{ 0, 0 };
const last_container = [_]u8{ 0x91, 0, last.len } ++ last.* ++ [_]u8{ 0, 0 };
const no_prefix_container = [_]u8{ 0x91, 0, 0, 0, 0 };

fn Decoder(comptime owned: bool) type {
    return if (owned) br.IncrementalStreamDecoder else br.IncrementalCopyStreamDecoder;
}

fn init(comptime owned: bool, allocator: std.mem.Allocator, history: []u8, options: Decoder(owned).Options) Decoder(owned) {
    return if (owned)
        Decoder(owned).initWithOptions(allocator, options)
    else
        Decoder(owned).initWithOptions(history, options);
}

fn expectFrame(decoder: anytype, wire: []const u8, expected: []const u8) !void {
    var scratch: [plain.len]u8 = undefined;
    const output = scratch[0..expected.len];
    var accepted: usize = 0;
    var written: usize = 0;
    while (true) {
        const next = try decoder.step(wire[accepted..@min(accepted + 1, wire.len)], output[written..@min(written + 1, output.len)]);
        accepted += next.progress.input_read;
        written += next.progress.output_written;
        if (next.status == .done) break;
        try t.expect(next.progress.input_read != 0 or next.progress.output_written != 0);
    }
    try decoder.finish();
    try t.expectEqual(wire.len, accepted);
    try t.expectEqualStrings(expected, output[0..written]);
}

noinline fn orderedFrames(comptime owned: bool) !void {
    const serialized_first = try br.parseSerializedSharedDictionary(&first_container);
    const serialized_last = try br.parseSerializedSharedDictionary(&last_container);
    const empty = try br.parseSerializedSharedDictionary(&no_prefix_container);
    // Thirteen configured slots leave exactly two slots for staged prefixes.
    const slots = [_][]const u8{""} ** (shared.max_raw_prefixes - 2);
    const options: Decoder(owned).Options = .{
        .dictionary_attachment_order = .call_order,
        .decode = .{ .allow_large_window = true, .max_window_bits = 25, .shared_dictionary = .{ .raw_prefixes = &slots } },
    };
    var history: [plain.len]u8 = undefined;
    var heap = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var decoder = init(owned, heap.allocator(), &history, options);
    defer if (owned) decoder.deinit();
    if (owned) try t.expectEqual(.need_input, (try decoder.step("", &.{})).status);
    try decoder.attachSerializedDictionary(&serialized_first);
    try decoder.attachRawDictionary(last);
    try decoder.attachSerializedDictionary(&empty);
    const bound = decoder.snapshot();
    try t.expectError(error.CorruptFrame, decoder.attachSerializedDictionary(&serialized_last));
    try t.expectError(error.CorruptFrame, decoder.attachRawDictionary("extra"));
    try t.expectEqualDeep(bound, decoder.snapshot());
    try t.expectEqual(@as(usize, 0), heap.allocations);
    try t.expect(!heap.has_induced_failure);
    heap.fail_index = std.math.maxInt(usize);
    try expectFrame(&decoder, &wide, plain);

    try decoder.nextFrame(options);
    try decoder.attachSerializedDictionary(&serialized_first);
    try decoder.attachSerializedDictionary(&serialized_last);
    try expectFrame(&decoder, &fixture.raw, plain);

    var configured = options;
    configured.decode.shared_dictionary = .{ .serialized = &serialized_first };
    try decoder.nextFrame(configured);
    try decoder.attachRawDictionary(last);
    try expectFrame(&decoder, &wide, plain);
}

test "Brotli stream contracts mixed dictionaries preserve call order across fragmented Large Window frames" {
    inline for (.{ false, true }) |owned| try orderedFrames(owned);
}

noinline fn refusedWindow(comptime owned: bool) !void {
    const serialized_first = try br.parseSerializedSharedDictionary(&first_container);
    var history: [plain.len]u8 = @splat(0x29);
    var heap = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var decoder = init(owned, heap.allocator(), &history, .{
        .dictionary_attachment_order = .call_order,
        .decode = .{ .allow_large_window = true, .max_window_bits = 24 },
    });
    defer if (owned) decoder.deinit();
    try decoder.attachSerializedDictionary(&serialized_first);
    try decoder.attachRawDictionary(last);
    var output: [plain.len]u8 = @splat(0x5a);
    const partial = try decoder.step(wide[0..1], &output);
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(@as(usize, 1), partial.progress.input_read);
    try t.expectEqual(@as(usize, 0), partial.progress.output_written);
    try t.expectError(error.OutputLimitExceeded, decoder.step(wide[1..], &output));
    const diagnostics = decoder.diagnostics();
    try t.expectEqual(@as(?br.Counter, 2), diagnostics.frame_input_read);
    try t.expectEqualStrings("raise_window_limit", diagnostics.recoverability_hint_name);
    try t.expectEqualSlices(u8, &([_]u8{0x5a} ** plain.len), &output);
    try t.expectEqualSlices(u8, &([_]u8{0x29} ** plain.len), &history);
    try t.expectEqual(@as(usize, 0), heap.allocations);
    try t.expect(!heap.has_induced_failure);
}

test "Brotli stream contracts ordered attachments respect declared window admission before output" {
    inline for (.{ false, true }) |owned| try refusedWindow(owned);
}

noinline fn staticComposition(comptime owned: bool, wire: []const u8) !void {
    const custom = try br.parseSerializedSharedDictionary(&fixture.serialized);
    const prefix = try br.parseSerializedSharedDictionary(&first_container);
    var history: [5]u8 = undefined;
    var decoder = init(owned, t.allocator, &history, .{ .dictionary_attachment_order = .call_order });
    defer if (owned) decoder.deinit();
    try decoder.attachSerializedDictionary(&custom);
    try decoder.attachSerializedDictionary(&prefix);
    const before = decoder.snapshot();
    try t.expectError(error.InvalidStreamState, decoder.attachSerializedDictionary(&custom));
    try t.expectEqualDeep(before, decoder.snapshot());
    try expectFrame(&decoder, wire, "hello");

    decoder.reset();
    try decoder.attachSerializedDictionary(&prefix);
    try decoder.attachSerializedDictionary(&custom);
    try expectFrame(&decoder, wire, "hello");
}

test "Brotli stream contracts ordered prefix-only attachments retain the custom word table" {
    const commands = [_]br.IncrementalTestSupport.HqCommand{.{
        .insert_start = 0,
        .insert_len = 0,
        .copy_len = 5,
        .has_copy = true,
        .source = .static,
        .dictionary_output_len = 5,
        .dictionary_address = 0,
    }};
    const custom_prefix_len = 3;
    const frame = try br.IncrementalTestSupport.encodeHqCommandPlan(t.allocator, "hello", &commands, .{
        .compound_dictionary_size = custom_prefix_len + first.len,
    });
    defer t.allocator.free(frame.bytes);
    inline for (.{ false, true }) |owned| try staticComposition(owned, frame.bytes);
}

test "Brotli stream contracts explicit compound order survives chunk joins and aliased append" {
    const serialized_first = try br.parseSerializedSharedDictionary(&first_container);
    const ordered = [_][]const u8{ first, last } ++ [_][]const u8{""} ** (shared.max_raw_prefixes - 2);
    const options: br.DecodeOptions = .{
        .allow_large_window = true,
        .max_window_bits = 25,
        .shared_dictionary = .{
            .raw_prefixes = &ordered,
            .serialized = &serialized_first,
            .append_serialized_prefix = false,
        },
    };
    var scratch: [wide.len]u8 = undefined;
    var output: [plain.len]u8 = undefined;
    try t.expectEqual(plain.len, try br.decodeStreamChunksIntoWithOptions(&.{ wide[0..1], wide[1..] }, &scratch, &output, options));
    try t.expectEqualStrings(plain, &output);

    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(t.allocator);
    try list.appendSlice(t.allocator, &wide);
    try t.expectEqual(plain.len, try br.decodeStreamAppendWithOptions(t.allocator, &list, list.items, options));
    try t.expectEqualSlices(u8, &wide, list.items[0..wide.len]);
    try t.expectEqualStrings(plain, list.items[wide.len..]);
}

test "Brotli stream contracts planned encoding uses the explicit compound prefix sequence" {
    const serialized_first = try br.parseSerializedSharedDictionary(&first_container);
    const raw: br.SharedDictionary = .{ .raw_prefixes = &.{ first, last } };
    var explicit = raw;
    explicit.serialized = &serialized_first;
    explicit.append_serialized_prefix = false;
    const baseline = try br.encodePlannedStreamWithOptionsAlloc(t.allocator, plain, .{
        .quality = 5,
        .shared_dictionary = raw,
    });
    defer t.allocator.free(baseline);
    const encoded = try br.encodePlannedStreamWithOptionsAlloc(t.allocator, plain, .{
        .quality = 5,
        .shared_dictionary = explicit,
    });
    defer t.allocator.free(encoded);
    try t.expectEqualSlices(u8, baseline, encoded);
    const summary = try br.summarizeStreamWithOptions(encoded, .{ .shared_dictionary = explicit });
    try t.expect(summary.shared_dictionary_copy_count != 0);
    const decoded = try br.decodeStreamAllocWithOptions(t.allocator, encoded, .{ .shared_dictionary = explicit });
    defer t.allocator.free(decoded);
    try t.expectEqualStrings(plain, decoded);
}
