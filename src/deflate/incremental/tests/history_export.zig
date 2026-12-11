const std = @import("std");
const t = std.testing;
const a = t.allocator;
const deflate = @import("../../../deflate.zig");
const deflate64 = @import("../../../deflate64.zig");
const fixtures = @import("rolling_semantic/fixtures.zig");
const Linear = @import("rolling_semantic/oracle.zig").Linear;
const Raw = deflate.RawDeflateIncrementalFixedLiteralDecoder;
const Zlib = deflate.ZlibIncrementalDecoder;
const Gzip = deflate.GzipIncrementalDecoder;
const Auto = deflate.ZlibOrGzipIncrementalDecoder;
const guard = 0xa5;
const window = Raw.required_history_len;

fn fill(bytes: []u8) void {
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i * 31 + i / 257);
}

fn expectHistory(decoder: anytype, expected: []const u8, saved: []u8) !void {
    try t.expectEqual(expected.len, decoder.retainedHistoryLen());
    @memset(saved, guard);
    const copied = try decoder.copyHistory(saved);
    try t.expectEqual(saved.ptr, copied.ptr);
    try t.expectEqualSlices(u8, expected, copied);
    try t.expect(std.mem.allEqual(u8, saved[copied.len..], guard));
}

test "Deflate sliding history export covers seeded wrapped zlib members and waiting states" {
    // Upstream zlib level 6 with a 40,073-byte preset and its final 700
    // bytes as plaintext. The first block has preset-dependent matches.
    const wire = "\x78\xbb\x98\x3e\xf1\x59\x1b\x52\x51\x33\x9a\x76\x47\xd3\x2e\x52\x00\x01\x00\x0e\x60\x5d\xd3";
    var dictionary: [40073]u8 = undefined;
    fill(&dictionary);
    const plain = dictionary[dictionary.len - 700 ..];
    const suffix = dictionary[dictionary.len - window ..];
    var expected: [window + 700]u8 = undefined;
    @memcpy(expected[0..window], suffix);
    @memcpy(expected[window..], plain);
    var saved: [window + 3]u8 = undefined;

    inline for (.{ Zlib, Auto }) |D| {
        var ring: [window]u8 = undefined;
        var decoder = try D.init(.{ .allow_concatenated = true }, &ring);
        try expectHistory(&decoder, "", &saved);
        _ = try decoder.step(wire[0..1], &.{});
        try expectHistory(&decoder, "", &saved);
        try t.expectError(error.NeedDictionary, decoder.step(wire[1..6], &.{}));
        try expectHistory(&decoder, "", &saved);
        try decoder.providePreparedDictionary(deflate.ZlibPreparedDictionary.init(&dictionary));
        try expectHistory(&decoder, suffix, &saved);
        var output: [700]u8 = undefined;
        const partial = try decoder.step(wire[6..], output[0..137]);
        try t.expectEqual(.need_output, partial.status);
        try t.expectEqual(@as(usize, 137), partial.progress.output_written);
        try t.expectEqualSlices(u8, plain[0..137], output[0..137]);
        const before = decoder.snapshot();
        try expectHistory(&decoder, expected[137..][0..window], &saved);
        try t.expectEqualDeep(before, decoder.snapshot());

        var small: [window - 1]u8 = @splat(guard);
        try t.expectError(error.OutputTooSmall, decoder.copyHistory(&small));
        try t.expect(std.mem.allEqual(u8, &small, guard));
        try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(&ring));
        try t.expectEqualDeep(before, decoder.snapshot());

        const rest = try decoder.step(wire[6 + partial.progress.input_read .. wire.len - 4], output[137..]);
        try t.expectEqual(@as(usize, 563), rest.progress.output_written);
        try t.expectEqualSlices(u8, plain, &output);
        try expectHistory(&decoder, expected[700..], &saved);
        _ = try decoder.step(wire[wire.len - 4 ..], &.{});
        try expectHistory(&decoder, expected[700..], &saved);
        // Committing the next header resets the previous member's history.
        _ = try decoder.step(wire[0..2], &.{});
        try expectHistory(&decoder, "", &saved);
        decoder.reset();
        try expectHistory(&decoder, "", &saved);
    }
}

test "Deflate sliding history export preserves descriptor and suffix borrows in the wrappers" {
    const stored = try deflate.encodeGzipStoredAlloc(a, "show");
    defer a.free(stored);
    var dictionary: [8]u8 = @splat('x');
    var catalog = [_]deflate.ZlibDictionaryEntry{
        deflate.ZlibDictionarySet.preparedEntry(deflate.ZlibPreparedDictionary.init(&dictionary)),
    };
    var ring: [window]u8 = undefined;
    var out: [4]u8 = undefined;
    var saved: [8]u8 = undefined;
    inline for (.{ Gzip, Auto }) |D| {
        var decoder = if (D == Gzip)
            try D.init(.{ .allow_concatenated = true }, &ring)
        else
            try D.initWithDictionarySet(.{ .allow_concatenated = true }, &ring, deflate.ZlibDictionarySet.fromEntries(&catalog));
        _ = try decoder.step(stored, &out);
        try expectHistory(&decoder, "show", &saved);
        const before = decoder.snapshot();
        try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(std.mem.asBytes(&decoder)));
        if (D == Auto) {
            try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(&dictionary));
            try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(std.mem.sliceAsBytes(catalog[0..])));
        }
        try t.expectEqualDeep(before, decoder.snapshot());
        _ = try decoder.step(stored[0..2], &.{});
        try expectHistory(&decoder, "", &saved);
        _ = try decoder.step(stored[2..], &out);
        try decoder.finish();
        try expectHistory(&decoder, "show", &saved);
    }

    var decoder = try Zlib.initWithDictionarySet(.{}, &ring, deflate.ZlibDictionarySet.fromEntries(&catalog));
    const stored_zlib = try deflate.encodeZlibStoredAlloc(a, "show");
    defer a.free(stored_zlib);
    _ = try decoder.step(stored_zlib, &out);
    try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(&dictionary));
    try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(std.mem.sliceAsBytes(catalog[0..])));
    try expectHistory(&decoder, "show", &saved);
}

test "Deflate sliding history export preserves the delivered prefix after failure" {
    const wire = "\x01\x04\x00\xfb\xffab";
    var ring: [window]u8 = undefined;
    var decoder = try Raw.initWithDictionary(.{}, &ring, "seed");
    var output: [4]u8 = undefined;
    const partial = try decoder.step(wire, &output);
    try t.expectEqual(.need_input, partial.status);
    try t.expectEqual(@as(usize, 2), partial.progress.output_written);
    try t.expectError(error.TruncatedFrame, decoder.finish());
    var saved: [8]u8 = undefined;
    const before = decoder.diagnostics();
    try expectHistory(&decoder, "seedab", &saved);
    try t.expectEqualDeep(before, decoder.diagnostics());
}

fn storedWrap(comptime D: type) !void {
    const window_len = D.required_history_len;
    const output_len = window_len + 997;
    const plain = try a.alloc(u8, output_len);
    defer a.free(plain);
    fill(plain);
    const wire = try deflate.encodeRawStoredSplitAlloc(a, plain, 16001);
    defer a.free(wire);
    const history = try a.alloc(u8, window_len);
    defer a.free(history);
    const saved = try a.alloc(u8, window_len + 1);
    defer a.free(saved);
    var decoder = try D.initWithHistory(.{ .max_distance = 257 }, history);
    var read: usize = 0;
    var written: usize = 0;
    var output: [3679]u8 = undefined;
    while (true) {
        const step = try decoder.step(wire[read..], &output);
        read += step.progress.input_read;
        try t.expectEqualSlices(u8, plain[written..][0..step.progress.output_written], output[0..step.progress.output_written]);
        written += step.progress.output_written;
        const retained = plain[written -| window_len..written];
        try expectHistory(&decoder, retained, saved);
        if (step.status == .done) break;
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    try decoder.finish();
    try t.expectEqual(wire.len, read);
    try t.expectEqual(plain.len, written);
    try expectHistory(&decoder, plain[plain.len - window_len ..], saved);
    decoder.reset();
    try expectHistory(&decoder, "", saved);
}

test "Deflate sliding history export retains complete 32 and 64 KiB stored windows" {
    try storedWrap(Raw);
    try storedWrap(deflate64.IncrementalDecoder);
    var no_history = Raw.init();
    _ = try no_history.step("\x01\x03\x00\xfc\xffabc", &.{});
    try t.expectEqual(@as(usize, 0), no_history.retainedHistoryLen());
    try t.expectEqual(@as(usize, 0), (try no_history.copyHistory(&.{})).len);
}

fn activeWrap(comptime D: type, fixture: fixtures.Fixture) !void {
    var storage: [D.recommended_history_len]u8 = undefined;
    var tables: struct {
        workspace: D.SemanticWorkspace = undefined,
        tail: [window]u8 = undefined,
    } = .{};
    var decoder = try D.initWithHistory(.{ .expected_output_len = fixture.payload.len }, &storage);
    try decoder.attachSemanticWorkspace(&tables.workspace);
    const saved = try a.alloc(u8, window + 3);
    defer a.free(saved);
    var output: [4095]u8 = undefined;
    const body = fixture.encoded[0..fixture.body_len];
    const staged = try decoder.step(body, &.{});
    try t.expectEqual(.need_output, staged.status);
    try t.expectEqual(.fast_dynamic_block, decoder.phase);
    try t.expectEqual(@as(usize, 0), decoder.retainedHistoryLen());
    var read = staged.progress.input_read;
    var written: usize = 0;
    var checked: usize = 0;
    var wrapped = false;
    while (true) {
        const step = try decoder.step(body[read..], &output);
        read += step.progress.input_read;
        const n = step.progress.output_written;
        try t.expectEqualSlices(u8, fixture.payload[written..][0..n], output[0..n]);
        written += n;
        const before = decoder.diagnostics();
        const delivered = decoder.semantic_delivered;
        const generated = decoder.semantic_generated_end;
        try expectHistory(&decoder, fixture.payload[written -| window..written], saved);
        if (decoder.phase == .fast_dynamic_block and delivered < generated) {
            checked += 1;
            const start = (decoder.semantic_prefix_start + delivered - decoder.retainedHistoryLen()) % storage.len;
            wrapped = wrapped or start + decoder.retainedHistoryLen() > storage.len;
            try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(storage[window..]));
            try t.expectError(error.InvalidBlockPlan, decoder.copyHistory(std.mem.asBytes(&tables)[@offsetOf(@TypeOf(tables), "workspace")..]));
        }
        try t.expectEqualDeep(before, decoder.diagnostics());
        try t.expectEqual(delivered, decoder.semantic_delivered);
        try t.expectEqual(generated, decoder.semantic_generated_end);
        if (step.status == .done) break;
        try t.expect(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    try t.expect(checked > 2);
    if (D == Raw) try t.expect(wrapped);
    try t.expectEqual(body.len, read);
    try t.expectEqual(fixture.payload.len, written);
}

test "Deflate sliding history export excludes pending bytes across rolling and linear generations" {
    const fixture = try fixtures.multiWindow(a, 0);
    defer fixture.deinit(a);
    try activeWrap(Raw, fixture);
    try activeWrap(Linear, fixture);
}
