const std = @import("std");
const br = @import("../../../br.zig");

const allocator = std.testing.allocator;
const encoders = .{
    br.IncrementalStoredStreamEncoder,
    br.IncrementalPlannedStreamEncoder,
    br.IncrementalStaticDictionaryStreamEncoder,
};
const Grants = struct { input: usize, output: usize };
const one_byte: Grants = .{ .input = 1, .output = 1 };
const tiny: Grants = .{ .input = 3, .output = 5 };
const ample: Grants = .{ .input = 128, .output = 128 };

fn feed(encoder: anytype, wire: *std.ArrayList(u8), plain: []const u8, grants: Grants) !void {
    const blocked = try encoder.step(plain[0..@min(1, plain.len)], &.{});
    try std.testing.expect(blocked.progress.input_read <= @min(1, plain.len));
    try std.testing.expectEqual(@as(usize, 0), blocked.progress.output_written);
    var position = blocked.progress.input_read;
    var output: [ample.output]u8 = undefined;
    while (position < plain.len) {
        const input = plain[position..][0..@min(grants.input, plain.len - position)];
        const step = try encoder.step(input, output[0..grants.output]);
        try std.testing.expect(step.progress.input_read <= input.len);
        try std.testing.expect(step.progress.output_written <= grants.output);
        try std.testing.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
        position += step.progress.input_read;
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
    }
}

fn drain(encoder: anytype, wire: *std.ArrayList(u8), output_grant: usize, final: bool) !void {
    const blocked = try encoder.step(&.{}, &.{});
    const expected: @TypeOf(blocked.status) = if (final) .done else .need_input;
    try std.testing.expectEqual(@as(usize, 0), blocked.progress.output_written);
    if (blocked.status == expected) return;
    try std.testing.expectEqual(.need_output, blocked.status);

    var output: [ample.output]u8 = undefined;
    while (true) {
        const step = try encoder.step(&.{}, output[0..output_grant]);
        try std.testing.expectEqual(@as(usize, 0), step.progress.input_read);
        try std.testing.expect(step.progress.output_written <= output_grant);
        try wire.appendSlice(allocator, output[0..step.progress.output_written]);
        if (step.status == expected) return;
        try std.testing.expectEqual(.need_output, step.status);
        try std.testing.expect(step.progress.output_written != 0);
    }
}

fn writeFragment(
    comptime Encoder: type,
    options: Encoder.Options,
    wire: *std.ArrayList(u8),
    plain: []const u8,
    grants: Grants,
    final: bool,
) !void {
    var encoder = Encoder.initWithOptions(allocator, options);
    defer encoder.deinit();
    const start = wire.items.len;
    try feed(&encoder, wire, plain, grants);
    if (final) try encoder.finish() else encoder.flush();
    try drain(&encoder, wire, grants.output, final);
    const snapshot = encoder.snapshot();
    try std.testing.expectEqual(@as(br.Counter, plain.len), snapshot.input_read);
    try std.testing.expectEqual(@as(br.Counter, plain.len), snapshot.stream_input);
    try std.testing.expectEqual(@as(br.Counter, wire.items.len - start), snapshot.output_written);
    try std.testing.expectEqual(@as(usize, 0), snapshot.buffered_input);
    try std.testing.expectEqual(@as(usize, 0), snapshot.pending_output);
}

fn expectDecoded(wire: []const u8, parts: []const []const u8) !void {
    var expected_len: usize = 0;
    for (parts) |part| expected_len += part.len;
    const decoded = try br.decodeStreamAllocExactSize(allocator, wire, expected_len);
    defer allocator.free(decoded);
    var position: usize = 0;
    for (parts) |part| {
        try std.testing.expectEqualSlices(u8, part, decoded[position..][0..part.len]);
        position += part.len;
    }
}

test "Brotli incremental stream offset joins empty, one-byte and two-byte fragments" {
    const head = "head";
    const middle = "xyz";
    const tail = "UV";
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(allocator);
    try writeFragment(br.IncrementalStoredStreamEncoder, .{}, &prefix, head, one_byte, false);

    inline for (encoders) |Encoder| {
        for (0..tail.len + 1) |final_len| {
            var reference: std.ArrayList(u8) = .empty;
            defer reference.deinit(allocator);
            for ([_]Grants{ ample, one_byte, tiny }) |grants| {
                var wire: std.ArrayList(u8) = .empty;
                defer wire.deinit(allocator);
                try wire.appendSlice(allocator, prefix.items);
                try writeFragment(Encoder, .{ .stream_offset = head.len, .block_len = 1 }, &wire, "", grants, false);
                try std.testing.expectEqual(prefix.items.len, wire.items.len);
                try writeFragment(Encoder, .{ .stream_offset = head.len, .block_len = 1 }, &wire, middle[0..1], grants, false);
                try writeFragment(Encoder, .{ .stream_offset = head.len + 1, .block_len = 1 }, &wire, middle[1..], grants, false);
                const final_start = wire.items.len;
                try writeFragment(Encoder, .{ .stream_offset = head.len + middle.len, .block_len = 1 }, &wire, tail[0..final_len], grants, true);
                if (final_len == 0) try std.testing.expectEqualSlices(u8, &.{0x03}, wire.items[final_start..]);
                try expectDecoded(wire.items, &.{ head, middle, tail[0..final_len] });
                if (reference.items.len == 0) {
                    try reference.appendSlice(allocator, wire.items);
                } else {
                    try std.testing.expectEqualSlices(u8, reference.items, wire.items);
                }
            }
        }
    }
}

test "Brotli incremental stream offset primes context and avoids predecessor short distances" {
    const head = ("Rq4@z8!" ** 32) ++ "\xfe\xff";
    const suffix = "xy" ++ ("A9b8-C7d6+E5f4!G" ** 24);
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(allocator);
    try writeFragment(br.IncrementalPlannedStreamEncoder, .{ .block_len = head.len, .stream = .{ .quality = 5 } }, &prefix, head, one_byte, false);

    var history: [head.len + suffix.len]u8 = undefined;
    var decoder = br.IncrementalCopyStreamDecoder.init(&history);
    var decoded: [head.len + 1]u8 = undefined;
    const first = try decoder.step(prefix.items, &decoded);
    try std.testing.expectEqual(.need_input, first.status);
    try std.testing.expectEqual(prefix.items.len, first.progress.input_read);
    try std.testing.expectEqual(head.len, first.progress.output_written);
    try std.testing.expectEqualSlices(u8, head, decoded[0..head.len]);
    try std.testing.expectEqual(@as(usize, 7), decoder.snapshot().last_distances[3]);

    for ([_]u4{ 0, 1, 5, 11 }) |quality| {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        try wire.appendSlice(allocator, prefix.items);
        try writeFragment(br.IncrementalPlannedStreamEncoder, .{
            .stream_offset = head.len,
            .stream = .{ .quality = quality },
            .block_len = suffix.len,
        }, &wire, suffix, one_byte, true);
        // An aligned RFC 7932 stored block with exactly two local context bytes.
        try std.testing.expectEqualSlices(u8, "\x08\x00\x08xy", wire.items[prefix.items.len..][0..5]);
        try expectDecoded(wire.items, &.{ head, suffix });
        const summary = try br.summarizeStream(wire.items);
        try std.testing.expect(summary.compressed_meta_block_count >= 2);
    }
}

test "Brotli incremental stream offset supports HQ final blocks" {
    const head = "predecessor\xc3\xa9";
    const suffix = "xy" ++ ("high-quality match payload\n" ** 8);
    var profile: br.HqProfile = .{};
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    try writeFragment(br.IncrementalStoredStreamEncoder, .{}, &wire, head, tiny, false);
    try writeFragment(br.IncrementalPlannedStreamEncoder, .{
        .stream_offset = head.len,
        .stream = .{ .quality = 11, .hq = .{ .block_len = suffix.len, .profile = &profile } },
    }, &wire, suffix, one_byte, true);
    try std.testing.expect(profile.passes != 0);
    try expectDecoded(wire.items, &.{ head, suffix });
}

test "Brotli incremental stream offset reuses the predecessor Large Window header" {
    const head = "large-window predecessor";
    const suffix = "xy" ++ ("large-window continuation\n" ** 12);
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    try writeFragment(br.IncrementalStoredStreamEncoder, .{
        .stream = .{ .window_bits = 25, .large_window = true },
    }, &wire, head, tiny, false);
    try writeFragment(br.IncrementalPlannedStreamEncoder, .{
        .stream_offset = head.len,
        .stream = .{ .window_bits = 25, .large_window = true, .quality = 5 },
    }, &wire, suffix, one_byte, true);
    const decoded = try br.decodeStreamAllocExactSizeWithOptions(
        allocator,
        wire.items,
        head.len + suffix.len,
        .{ .allow_large_window = true },
    );
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, head ++ suffix, decoded);
}

test "Brotli incremental stream offset preserves saturated window geometry above 4 GiB" {
    const saturated_offset = (1 << 10) - 16;
    const low_offset: br.Counter = 13;
    const wide_offset = (@as(br.Counter, 1) << 32) + low_offset;
    const suffix = "XYquot;quot;";
    const head: [saturated_offset]u8 = @splat(0xa5);

    inline for (encoders) |Encoder| {
        var options: Encoder.Options = .{
            .stream = .{ .window_bits = 10 },
            .stream_offset = wide_offset,
            .max_input_len = suffix.len,
        };
        if (comptime Encoder == br.IncrementalPlannedStreamEncoder) options.stream.quality = 5;
        var wide: std.ArrayList(u8) = .empty;
        defer wide.deinit(allocator);
        try writeFragment(Encoder, options, &wide, suffix, one_byte, true);

        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        try writeFragment(br.IncrementalStoredStreamEncoder, .{ .stream = .{ .window_bits = 10 } }, &wire, &head, ample, false);
        const prefix_len = wire.items.len;
        options.stream_offset = saturated_offset;
        try writeFragment(Encoder, options, &wire, suffix, tiny, true);
        try std.testing.expectEqualSlices(u8, wide.items, wire.items[prefix_len..]);
        try expectDecoded(wire.items, &.{ &head, suffix });

        if (comptime Encoder == br.IncrementalStaticDictionaryStreamEncoder) {
            const summary = try br.summarizeStream(wire.items);
            try std.testing.expect(summary.static_dictionary_copy_count != 0);
            var low: std.ArrayList(u8) = .empty;
            defer low.deinit(allocator);
            options.stream_offset = low_offset;
            try writeFragment(Encoder, options, &low, suffix, ample, true);
            try std.testing.expect(!std.mem.eql(u8, wide.items, low.items));
        }
    }
}

test "Brotli incremental stream offset bases a RAW compound dictionary copy on prior plaintext" {
    const head = "the preceding fragment already occupies the Brotli window";
    var dictionary_bytes: [256]u8 = undefined;
    var random: u32 = 0xa341_316c;
    for (&dictionary_bytes) |*byte| {
        random = random *% 1_664_525 +% 1_013_904_223;
        byte.* = @truncate(random >> 24);
    }
    const shared: br.SharedDictionary = .{ .raw_prefixes = &.{&dictionary_bytes} };
    const decode_options: br.DecodeOptions = .{ .shared_dictionary = shared };
    var suffix: [2 + dictionary_bytes.len]u8 = undefined;
    @memcpy(suffix[0..2], "XY");
    @memcpy(suffix[2..], &dictionary_bytes);

    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(allocator);
    try writeFragment(br.IncrementalStoredStreamEncoder, .{}, &wire, head, one_byte, false);
    try writeFragment(br.IncrementalPlannedStreamEncoder, .{
        .stream_offset = head.len,
        .stream = .{ .quality = 5, .shared_dictionary = shared },
        .block_len = suffix.len,
    }, &wire, &suffix, tiny, true);
    const summary = try br.summarizeStreamWithOptions(wire.items, decode_options);
    try std.testing.expect(summary.shared_dictionary_copy_count != 0);
    const decoded = try br.decodeStreamAllocExactSizeWithOptions(allocator, wire.items, head.len + suffix.len, decode_options);
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, head, decoded[0..head.len]);
    try std.testing.expectEqualSlices(u8, &suffix, decoded[head.len..]);
}

test "Brotli incremental stream offset accounts for metadata without consuming plaintext" {
    const head = "abcd";
    const configured = "configured";
    const queued = "queued";
    inline for (encoders) |Encoder| {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        try writeFragment(br.IncrementalStoredStreamEncoder, .{}, &wire, head, ample, false);
        var encoder = Encoder.initWithOptions(allocator, .{
            .stream = .{ .metadata = configured },
            .stream_offset = head.len,
            .max_input_len = 1,
        });
        defer encoder.deinit();
        try feed(&encoder, &wire, "x", one_byte);
        try encoder.writeMetadata(queued);
        try encoder.finish();
        try drain(&encoder, &wire, one_byte.output, true);
        try std.testing.expectEqual(@as(br.Counter, 1), encoder.snapshot().stream_input);

        var metadata: [configured.len + queued.len]u8 = undefined;
        var lengths: [3]usize = undefined;
        var history: [head.len + 1]u8 = undefined;
        var decoded: [head.len + 2]u8 = undefined;
        var decoder = br.IncrementalCopyStreamDecoder.initWithOptions(&history, .{
            .metadata_output = &metadata,
            .metadata_block_lengths = &lengths,
        });
        const step = try decoder.step(wire.items, &decoded);
        try std.testing.expectEqual(.done, step.status);
        try std.testing.expectEqual(wire.items.len, step.progress.input_read);
        try std.testing.expectEqualSlices(u8, head ++ "x", decoded[0..step.progress.output_written]);
        try std.testing.expectEqualSlices(u8, configured ++ queued, metadata[0..decoder.snapshot().metadata_written]);
        try std.testing.expectEqual(@as(br.Counter, 2), decoder.snapshot().metadata_block_count);
        try std.testing.expectEqualSlices(usize, &.{ configured.len, queued.len }, lengths[0..decoder.snapshot().metadata_blocks_captured]);
    }
}

test "Brotli incremental stream offset preflights overflow and supports reset and nextStream" {
    const controls = [_][]const u8{
        "\x50\x00\x10ABCDEF\x03",
        "\x50\x00\x10ABCDEF\x03",
        "\xa2\x00\x00\x3c\xc0\x06\x8c\xed\x6d\x40\xc0\x12\x00\xe9\x8e",
    };
    const suffix = "XYquot;";
    const maximum: br.Counter = std.math.maxInt(br.Counter);
    inline for (encoders, controls) |Encoder, zero_wire| {
        var encoder = Encoder.initWithOptions(allocator, .{ .stream_offset = maximum - @as(br.Counter, suffix.len), .block_len = 8 });
        defer encoder.deinit();
        var output: [1]u8 = .{0xa5};
        var reference: std.ArrayList(u8) = .empty;
        defer reference.deinit(allocator);
        for (0..2) |iteration| {
            const before = encoder.snapshot();
            try std.testing.expectError(error.IntegerOverflow, encoder.step(suffix ++ "!", &output));
            try std.testing.expectEqual(before, encoder.snapshot());
            try std.testing.expectEqualSlices(u8, &.{0xa5}, &output);
            var wire: std.ArrayList(u8) = .empty;
            defer wire.deinit(allocator);
            try feed(&encoder, &wire, suffix, tiny);
            try std.testing.expectEqual(@as(br.Counter, suffix.len), encoder.snapshot().stream_input);
            const full = encoder.snapshot();
            try std.testing.expectError(error.IntegerOverflow, encoder.step("!", &output));
            try std.testing.expectEqual(full, encoder.snapshot());
            try std.testing.expectEqualSlices(u8, &.{0xa5}, &output);
            try encoder.finish();
            try drain(&encoder, &wire, one_byte.output, true);
            if (iteration == 0) {
                try reference.appendSlice(allocator, wire.items);
                encoder.reset();
            } else {
                try std.testing.expectEqualSlices(u8, reference.items, wire.items);
            }
        }

        try encoder.nextStream(.{ .stream_offset = 0, .block_len = 8 });
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        try feed(&encoder, &wire, "ABCDEF", one_byte);
        try encoder.finish();
        try drain(&encoder, &wire, one_byte.output, true);
        try std.testing.expectEqualSlices(u8, zero_wire, wire.items);
        try expectDecoded(wire.items, &.{"ABCDEF"});
    }
}
