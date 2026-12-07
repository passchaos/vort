//! The level encoder retains the match planners' tables, the single-sequence
//! emitter's buffers and the Huffman tree candidates of every block.
const std = @import("std");

fn fill(input: []u8, seed: u32) void {
    var state: u32 = seed;
    for (input, 0..) |*byte, i| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = if (i >= 6000 and i % 5 == 0) input[i - 6000] else @truncate((state >> 24) % 180 + 20);
    }
}

/// Random bytes with long copies of earlier ranges, so the three parsers
/// find matches of different lengths and the emitters build real tables.
fn mixed(random: std.Random, out: []u8) void {
    random.bytes(out);
    var offset: usize = 4096;
    while (offset + 1024 < out.len) {
        const source = random.uintLessThan(usize, offset - 1024);
        const len = 64 + random.uintLessThan(usize, 960);
        @memcpy(out[offset..][0..len], out[source..][0..len]);
        offset += len + random.uintLessThan(usize, 2048);
    }
}

/// A warmed call of levels 1 and 3 allocates nothing, and levels 7 and 19
/// stay below the bound recorded with the retention.
pub fn allocationContracts(comptime C: type) !void {
    const a = std.testing.allocator;
    const input = try a.alloc(u8, 1 << 20);
    defer a.free(input);
    fill(input, 0x243f_6a88);
    for ([_]c_int{ 1, 3, 7, 19 }) |level| {
        var failing = std.testing.FailingAllocator.init(a, .{});
        var encoder = C.LevelFrameEncoder.init(failing.allocator());
        defer encoder.deinit();
        _ = try encoder.encodeScratch(input, level);
        _ = try encoder.encodeScratch(input, level);
        const before = failing.allocations;
        const wire = try encoder.encodeScratch(input, level);
        const events = failing.allocations - before;
        const bound: usize = if (level <= 3) 0 else 128;
        if (events > bound) {
            std.debug.print("level {d}: {d} allocation events on a warmed call, bound {d}\n", .{ level, events, bound });
            return error.TestUnexpectedResult;
        }
        const decoded = try C.decodeFrameAlloc(a, wire);
        defer a.free(decoded);
        try std.testing.expectEqualSlices(u8, input, decoded);
    }
}

/// The retained planners return the tokens and the statistics of the
/// allocating planners for the same options.
pub fn plannerContracts(comptime S: type) !void {
    const a = std.testing.allocator;
    var rng = std.Random.DefaultPrng.init(0x9a1f_0c3d);
    const random = rng.random();
    var buffer: [131072]u8 = undefined;
    var scratch: S.BlockScratch = .{};
    defer scratch.deinit(a);
    for ([_]usize{ 16 * 1024, 32 * 1024, 33 * 1024, 100 * 1024, 131072 }) |len| {
        const block = buffer[0..len];
        mixed(random, block);
        const options = S.hashParserOptions(len);
        for ([_]S.HashParser{ .greedy, .lazy, .optimal }) |parser| {
            const plan = try scratch.planHashTokens(a, block, options, parser);
            const reference = switch (parser) {
                .greedy => try S.referenceGreedy(a, block, options),
                .lazy => try S.referenceLazy(a, block, options),
                .optimal => try S.referenceOptimal(a, block, options),
            };
            defer reference.deinit(a);
            try std.testing.expectEqualSlices(S.Token, reference.tokens, plan.tokens);
            try std.testing.expectEqual(reference.stats, plan.stats);
        }
    }
}
