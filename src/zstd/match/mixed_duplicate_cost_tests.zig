//! The mixed-candidate duplicate search prices every candidate that passes
//! the length prune. Blocks too long for the duplicate index do it through
//! the winner cost cache; these contracts compare that search with the
//! uncached reference on content that makes both evaluate many candidates.
const std = @import("std");

/// Copies of one 48-byte record, each differing from its predecessor in a
/// few positions, so long matches keep appearing at growing lengths.
fn nearDuplicateRecords(random: std.Random, out: []u8) void {
    var record: [48]u8 = undefined;
    random.bytes(&record);
    var offset: usize = 0;
    while (offset < out.len) {
        const len = @min(record.len, out.len - offset);
        @memcpy(out[offset..][0..len], record[0..len]);
        offset += len;
        var mutations = 1 + random.uintLessThan(usize, 3);
        while (mutations != 0) : (mutations -= 1) record[random.uintLessThan(usize, record.len)] = random.int(u8);
    }
}

/// Text-like bytes drawn from a small vocabulary of words.
fn lowEntropyText(random: std.Random, out: []u8) void {
    const words = [_][]const u8{ "the", "and", "for", "was", "with", "his", "her", "that", "this", "from", "have", "not" };
    var offset: usize = 0;
    while (offset < out.len) {
        const word = words[random.uintLessThan(usize, words.len)];
        const len = @min(word.len + 1, out.len - offset);
        @memcpy(out[offset..][0..@min(word.len, len)], word[0..@min(word.len, len)]);
        if (len > word.len) out[offset + word.len] = ' ';
        offset += len;
    }
}

/// A 37-byte period with a random byte at every fiftieth position.
fn periodicNoise(random: std.Random, out: []u8) void {
    var period: [37]u8 = undefined;
    random.bytes(&period);
    for (out, 0..) |*byte, index| byte.* = if (index % 50 == 49) random.int(u8) else period[index % period.len];
}

/// Random bytes with 200-byte chunks copied from random earlier positions.
fn sparseRepeats(random: std.Random, out: []u8) void {
    random.bytes(out);
    var offset: usize = 200;
    while (offset + 200 < out.len) {
        // The source lies entirely before the destination, so the copy
        // never overlaps itself.
        const source = random.uintLessThan(usize, offset - 199);
        @memcpy(out[offset..][0..200], out[source..][0..200]);
        offset += 1 + random.uintLessThan(usize, 900);
    }
}

fn expectCandidate(expected: anytype, actual: @TypeOf(expected)) !void {
    try std.testing.expectEqual(expected.literal_len, actual.literal_len);
    try std.testing.expectEqual(expected.offset, actual.offset);
    try std.testing.expectEqual(expected.match_len, actual.match_len);
    try std.testing.expectEqual(expected.literal_end, actual.literal_end);
    try std.testing.expectEqual(expected.payload_len, actual.payload_len);
    try std.testing.expectEqual(expected.kind, actual.kind);
}

pub fn contracts(comptime Support: type) !void {
    const generators = [_]*const fn (std.Random, []u8) void{ nearDuplicateRecords, lowEntropyText, periodicNoise, sparseRepeats };
    var rng = std.Random.DefaultPrng.init(0x6d17_c057);
    const random = rng.random();
    var buffer: [131072]u8 = undefined;
    const allowed = Support.KindSet{ .duplicate = true, .repeated = true };
    var queries: u64 = 0;
    var rejected: u64 = 0;
    var false_rejections: u64 = 0;
    var bound_violations: u64 = 0;
    for (generators) |generate| {
        for ([_]usize{ 65536 + 1, 100_000, 131072 }) |len| {
            const block = buffer[0..len];
            generate(random, block);
            var cache = try Support.CostCache.init(block);
            var tracked = try Support.TrackedCache.init(block);
            var start: usize = 0;
            while (start + 64 < block.len) : (start += 997) {
                var reference: [Support.candidate_count]Support.Candidate = undefined;
                var cached: [Support.candidate_count]Support.Candidate = undefined;
                const reference_count = try Support.candidates(&.{}, block, start, 0, allowed, null, null, null, &reference);
                const cached_count = try Support.candidates(&.{}, block, start, 0, allowed, null, &cache, null, &cached);
                try std.testing.expectEqual(reference_count, cached_count);
                for (reference[0..reference_count], cached[0..cached_count]) |expected, actual| try expectCandidate(expected, actual);
                const reference_global = try Support.global(block, start, null, null, null);
                const cached_global = try Support.global(block, start, null, &cache, null);
                try std.testing.expectEqualDeep(reference_global, cached_global);
                const reference_cursor = try Support.cursor(block, start, null, null, null);
                const cached_cursor = try Support.cursor(block, start, null, &cache, null);
                try std.testing.expectEqualDeep(reference_cursor, cached_cursor);
                // The tracked cache reports how often the lower bound
                // rejected a candidate and whether a rejection was wrong.
                _ = try Support.finder(true, false, block, start, &tracked, null);
            }
            queries += tracked.inner.work.cost_queries;
            rejected += tracked.bound_work.rejected;
            false_rejections += tracked.bound_work.false_rejections;
            bound_violations += tracked.bound_work.bound_violations;
        }
    }
    // The content must exercise the pruning; an unexercised comparison
    // would pass without the cache ever rejecting anything.
    try std.testing.expect(queries > 10_000);
    try std.testing.expect(rejected > 1_000);
    try std.testing.expectEqual(@as(u64, 0), false_rejections);
    try std.testing.expectEqual(@as(u64, 0), bound_violations);
}
