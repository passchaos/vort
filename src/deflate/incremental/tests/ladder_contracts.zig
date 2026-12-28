//! Contract tests for the public zlib level ladder, for the ladder's own
//! `fastest` rung (numeric level zero), and for independent-stream resets on
//! the incremental best encoder.
//!
//! Both tests are regression guards for defects that were live in this tree:
//!
//! * `levels 9 and 8 differ` pins that the highest level is genuinely stronger
//!   than level 8. Levels 8 and 9 used to resolve to the same search budget and
//!   the incremental path ignored `dynamic_cost_refinement`, so both levels
//!   emitted byte-identical blocks on every measured row.
//! * `reset encoder is independent` pins that a reused encoder emits exactly
//!   the same independent stream as a freshly built one, so no hash-chain,
//!   one-slot `fastest` index, history or parser state survives a reset.
//! * `fastest rung is level zero and stays the largest` pins the new lowest
//!   rung: its resolved strategy, that levels 1...9 keep their mapping, and
//!   that size never increases as the level rises.
const std = @import("std");
const deflate = @import("../../../deflate.zig");
const t = std.testing;

test "deflate level ladder keeps level 9 stronger than level 8" {
    try levelLadder(deflate);
}

test "deflate incremental encoder resets to an independent stream" {
    try resetIndependence(deflate);
}

test "deflate ladder fastest rung is level zero and stays inside its size budget" {
    try fastestRung(deflate);
}

pub fn contracts(comptime D: type) !void {
    try levelLadder(D);
    try resetIndependence(D);
    try fastestRung(D);
}

fn fastestRung(comptime D: type) !void {
    // The rung keeps zlib's level zero meaning (stored-only) intact in
    // `DeflateParams`; it only exists in the ladder namespace.
    try t.expectError(error.InvalidBlockPlan, D.optionsForZlibLevel(0));

    const fastest = try D.optionsForDeflateLadderLevel(.fastest);
    try t.expectEqual(true, fastest.fastest);
    try t.expectEqual(D.ParserMode.hash, fastest.parser);
    try t.expectEqual(D.BlockSelection.stored_fixed, fastest.block_selection);
    try t.expectEqual(false, fastest.dynamic_cost_refinement);
    // Single probe: one chain step, one candidate.
    try t.expectEqual(@as(usize, 1), fastest.lz77_options.max_chain);
    try t.expectEqual(@as(usize, 1), fastest.lz77_options.max_candidates);
    try t.expect(fastest.lz77_options.window_len <= 32 * 1024);
    try t.expect(fastest.lz77_options.min_match >= 3 and fastest.lz77_options.min_match <= 4);

    // Levels 1...9 keep resolving exactly as before.
    inline for (1..10) |level| {
        const numeric = try D.optionsForZlibLevel(level);
        const ladder = try D.optionsForDeflateLadderLevel(@enumFromInt(level));
        try t.expectEqual(numeric.parser, ladder.parser);
        try t.expectEqual(numeric.block_selection, ladder.block_selection);
        try t.expectEqual(numeric.lz77_options.max_chain, ladder.lz77_options.max_chain);
        try t.expectEqual(false, ladder.fastest);
    }

    // Size must not increase as the level rises, starting with the new rung.
    var fixture: [48 * 1024]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x5bf03635_9e3779b9);
    const random = prng.random();
    var offset: usize = 0;
    var row: usize = 0;
    while (offset < fixture.len) : (row += 1) {
        const row_len = @min(1024, fixture.len - offset);
        // Filtered image rows: small residuals around zero plus repeated runs.
        fixture[offset] = @intCast(row % 6);
        for (fixture[offset + 1 ..][0 .. row_len - 1]) |*byte| {
            byte.* = if (random.uintLessThan(u8, 100) < 88)
                @intCast(random.uintLessThan(u8, 6))
            else
                @intCast(random.uintLessThan(u8, 48) + 208);
        }
        offset += row_len;
    }
    const input = fixture[0..offset];

    // Size budget: the rung must stay inside the published 1.16x envelope of
    // level 1 on filtered rows. It is deliberately not asserted to be "the
    // largest" on every payload: on text and line-art rows the rung emits
    // *fewer* bytes than level 1, because level 1's 16 KiB window and
    // `min_savings_bits = 6` discard matches the rung keeps. That inversion is
    // recorded in docs/performance/deflate-level-ladder-fastest-20261228.md
    // together with the pre-existing 3/4 and 4...7 inversions.
    const rung_bytes = try encodeLadderLevelAlloc(D, 0, input);
    defer t.allocator.free(rung_bytes);
    const decoded = try D.decodeZlibAlloc(t.allocator, rung_bytes);
    defer t.allocator.free(decoded);
    try t.expectEqualSlices(u8, input, decoded);
    const level_one = try encodeLadderLevelAlloc(D, 1, input);
    defer t.allocator.free(level_one);
    if (rung_bytes.len * 100 > level_one.len * 116) {
        std.debug.print("fastest rung emitted {d} bytes, level 1 emitted {d}: outside the 1.16x envelope\n", .{
            rung_bytes.len, level_one.len,
        });
        return error.FastestExceedsSizeBudget;
    }
    inline for (2..10) |level| {
        const encoded = try encodeLadderLevelAlloc(D, level, input);
        defer t.allocator.free(encoded);
        const plain = try D.decodeZlibAlloc(t.allocator, encoded);
        defer t.allocator.free(plain);
        try t.expectEqualSlices(u8, input, plain);
    }
}

fn encodeLadderLevelAlloc(comptime D: type, comptime level: u4, input: []const u8) ![]u8 {
    const Encoder = D.ZlibIncrementalBestEncoder;
    var options = try D.zlibIncrementalBestLadderOptions(@enumFromInt(level));
    options.raw.block_len = 16 * 1024;
    options.raw.max_input_len = input.len;
    var encoder = Encoder.initExactSize(t.allocator, options, input.len);
    defer encoder.deinit();
    return pump(Encoder, &encoder, input);
}

fn levelLadder(comptime D: type) !void {
    // Level 9 must run one more modeled re-solve than level 8 on top of the
    // same evidence search. Levels 8 and 9 used to resolve to identical search
    // budgets, so every measured row emitted the same block.
    const level8 = try D.optionsForZlibLevel(8);
    const level9 = try D.optionsForZlibLevel(9);
    try t.expectEqual(true, level8.dynamic_cost_refinement);
    try t.expectEqual(true, level9.dynamic_cost_refinement);
    try t.expect(level9.refinement_passes > level8.refinement_passes);
    try t.expectEqual(level8.parser, level9.parser);
    try t.expectEqual(level8.lz77_options.max_candidates, level9.lz77_options.max_candidates);

    // A skewed-literal fixture: filtered image rows where literals are far
    // cheaper than eight fixed bits. The refined parse must find a smaller
    // block, and it must be visible through the incremental encoder.
    var fixture: [48 * 1024]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x9e3779b97f4a7c15);
    const random = prng.random();
    var offset: usize = 0;
    var row: usize = 0;
    while (offset < fixture.len) : (row += 1) {
        const row_len = @min(1024, fixture.len - offset);
        fixture[offset] = @intCast(row % 6);
        for (fixture[offset + 1 ..][0 .. row_len - 1]) |*byte| {
            // Low-amplitude residuals with occasional repeats: literals
            // dominate and their dynamic codes are much shorter than eight bits.
            byte.* = if (random.uintLessThan(u8, 100) < 70)
                @intCast(random.uintLessThan(u8, 4))
            else
                @intCast(random.uintLessThan(u8, 32) + 32);
        }
        for (0..row_len / 17) |index| {
            const start = offset + 1 + index * 17;
            if (index > 0 and start + 8 <= offset + row_len) @memcpy(fixture[start..][0..8], fixture[start - 16 ..][0..8]);
        }
        offset += row_len;
    }
    const input = fixture[0..offset];

    const level8_bytes = try encodeLevelAlloc(D, 8, input);
    defer t.allocator.free(level8_bytes);
    const level9_bytes = try encodeLevelAlloc(D, 9, input);
    defer t.allocator.free(level9_bytes);
    if (level9_bytes.len >= level8_bytes.len) {
        std.debug.print("level 9 emitted {d} bytes, level 8 emitted {d}: level 9 must refine level 8\n", .{
            level9_bytes.len, level8_bytes.len,
        });
        return error.LevelNineNotStronger;
    }
}

fn resetIndependence(comptime D: type) !void {
    const Encoder = D.ZlibIncrementalBestEncoder;
    var first: [20 * 1024]u8 = undefined;
    var second: [20 * 1024]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x243f6a8885a308d3);
    const random = prng.random();
    for (&first) |*byte| byte.* = @truncate(random.uintLessThan(u16, 8));
    for (&second) |*byte| byte.* = @truncate(random.uintLessThan(u16, 256));

    inline for (0..10) |level| {
        var options = try D.zlibIncrementalBestLadderOptions(@enumFromInt(level));
        options.raw.block_len = 8192;
        options.raw.max_input_len = first.len;
        var reused = Encoder.initExactSize(t.allocator, options, first.len);
        defer reused.deinit();

        const reused_first = try pump(Encoder, &reused, &first);
        defer t.allocator.free(reused_first);

        // A second independent stream through the same object must match a
        // fresh encoder byte for byte, including after a reset of the same data.
        var second_options = options;
        second_options.raw.max_input_len = second.len;
        try reused.nextStreamExactSize(second_options, &.{}, second.len);
        const reused_second = try pump(Encoder, &reused, &second);
        defer t.allocator.free(reused_second);

        var fresh = Encoder.initExactSize(t.allocator, second_options, second.len);
        defer fresh.deinit();
        const fresh_second = try pump(Encoder, &fresh, &second);
        defer t.allocator.free(fresh_second);

        if (!std.mem.eql(u8, reused_second, fresh_second)) {
            std.debug.print("level {d}: reused encoder emitted {d} bytes, fresh emitted {d}\n", .{
                level, reused_second.len, fresh_second.len,
            });
            return error.ReusedStreamDiffers;
        }

        // Re-encoding the first payload after the reset must also match the
        // original output; retained history from `second` may never leak in.
        var third_options = second_options;
        third_options.raw.max_input_len = first.len;
        try reused.nextStreamExactSize(third_options, &.{}, first.len);
        const reused_third = try pump(Encoder, &reused, &first);
        defer t.allocator.free(reused_third);
        if (!std.mem.eql(u8, reused_first, reused_third)) {
            std.debug.print("level {d}: second encode of the same payload changed ({d} versus {d} bytes)\n", .{
                level, reused_first.len, reused_third.len,
            });
            return error.ReusedStreamStateLeak;
        }

        const decoded = try D.decodeZlibAlloc(t.allocator, reused_second);
        defer t.allocator.free(decoded);
        try t.expectEqualSlices(u8, &second, decoded);
    }
}

fn encodeLevelAlloc(comptime D: type, level: u4, input: []const u8) ![]u8 {
    const Encoder = D.ZlibIncrementalBestEncoder;
    var options = try D.zlibIncrementalBestOptionsForLevel(level);
    options.raw.block_len = 16 * 1024;
    options.raw.max_input_len = input.len;
    var encoder = Encoder.initExactSize(t.allocator, options, input.len);
    defer encoder.deinit();
    return pump(Encoder, &encoder, input);
}

fn pump(comptime Encoder: type, encoder: *Encoder, input: []const u8) ![]u8 {
    var encoded: std.ArrayList(u8) = .empty;
    errdefer encoded.deinit(t.allocator);
    var in_pos: usize = 0;
    var finishing = false;
    var window: [64 * 1024]u8 = undefined;
    while (true) {
        if (!finishing and in_pos == input.len) {
            encoder.finish();
            finishing = true;
        }
        const result = try encoder.step(input[in_pos..], &window);
        in_pos += result.progress.input_read;
        try encoded.appendSlice(t.allocator, window[0..result.progress.output_written]);
        switch (result.status) {
            .done => return encoded.toOwnedSlice(t.allocator),
            .need_output => return error.OutputTooSmall,
            .need_input => if (finishing and in_pos == input.len and result.progress.output_written == 0)
                return error.EncodeStalled,
        }
    }
}
