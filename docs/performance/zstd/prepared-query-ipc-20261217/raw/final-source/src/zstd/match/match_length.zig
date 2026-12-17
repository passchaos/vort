const std = @import("std");
const source_mod = @import("controlled_source.zig");
pub const Match = source_mod.Match;
const Source = source_mod.Source;
const minimum_match = 3;

/// Reject the common short prefixless candidate without an outlined call.
/// All guards retain the established candidate, window, minimum order.
pub inline fn matchAtLinear(source: Source, position: usize, candidate: usize) Match {
    const absolute = source.prefixLen() + position;
    if (candidate >= absolute or absolute - candidate > source.window_len or source.block.len - position < minimum_match) return .{};
    if (source.dictionary.len == 0 and source.history.len == 0 and source.block.len - position >= 8) {
        const difference = loadWord(source.block, candidate) ^ loadWord(source.block, position);
        if (difference != 0)
            return finishMatch(@as(usize, @ctz(difference)) >> 3, absolute - candidate);
        return extendBlock(source.block, position, candidate, absolute - candidate);
    }
    return scan(source, position, candidate);
}

/// Internal linear-parser entry after its existing candidate/window checks.
/// The caller proves profiling is disabled, a prefixless block, remaining >= 8, candidate < position,
/// and distance == position - candidate. The immutable query word is prepared
/// once for the current position and shared by all of its probes.
pub inline fn matchAtPrepared(block: []const u8, position: usize, candidate: usize, distance: usize, query_word: u64) Match {
    const difference = loadWord(block, candidate) ^ query_word;
    if (difference != 0)
        return finishMatch(@as(usize, @ctz(difference)) >> 3, distance);
    return extendBlock(block, position, candidate, distance);
}

/// The first word is already equal. Preserve the second word, SIMD, tail order
/// and start at eight so extension never reloads the first word.
noinline fn extendBlock(block: []const u8, position: usize, candidate: usize, distance: usize) Match {
    const maximum = block.len - position;
    var offset: usize = 8;
    if (maximum >= 16) {
        const second = loadWord(block, candidate + 8) ^ loadWord(block, position + 8);
        if (second != 0)
            return finishMatch(8 + (@as(usize, @ctz(second)) >> 3), distance);
        offset = 16;
    }
    while (offset + 32 <= maximum) : (offset += 32) {
        const left: @Vector(32, u8) = block[candidate + offset ..][0..32].*;
        const right: @Vector(32, u8) = block[position + offset ..][0..32].*;
        const mismatches: u32 = @bitCast(left != right);
        if (mismatches != 0)
            return finishMatch(offset + @as(usize, @ctz(mismatches)), distance);
    }
    while (offset < maximum) : (offset += 1)
        if (block[candidate + offset] != block[position + offset]) return finishMatch(offset, distance);
    return finishMatch(offset, distance);
}

inline fn loadWord(bytes: []const u8, offset: usize) u64 {
    return std.mem.readInt(u64, bytes[offset..][0..8], .little);
}

/// Exact vector extension across virtual span boundaries. Immutable lookahead
/// verifies overlapping copies by the same recurrence as Source.match's oracle.
/// Optimal keeps the original guard and scanner in one outlined call boundary.
pub noinline fn matchAt(source: Source, position: usize, candidate: usize) Match {
    const absolute = source.prefixLen() + position;
    if (candidate >= absolute or absolute - candidate > source.window_len or source.block.len - position < minimum_match) return .{};
    return scanBody(source, position, candidate);
}

noinline fn scan(source: Source, position: usize, candidate: usize) Match {
    return scanBody(source, position, candidate);
}

inline fn scanBody(source: Source, position: usize, candidate: usize) Match {
    const absolute = source.prefixLen() + position;
    // One-shot blocks have no dictionary or prefix history, so every compared
    // byte lives in the block and the span selection can be skipped.
    if (source.dictionary.len == 0 and source.history.len == 0)
        return matchAtBlock(source.block, position, candidate, absolute);
    var length: usize = 0;
    const maximum = source.block.len - position;
    while (length < maximum) {
        const at = candidate + length;
        const span = if (at < source.dictionary.len) source.dictionary[at..] else if (at < source.prefixLen()) source.history[at - source.dictionary.len ..] else source.block[at - source.prefixLen() ..];
        const limit = @min(span.len, maximum - length);
        var offset: usize = 0;
        // Most hash candidates match only a few bytes. Check one or two words
        // before entering the 32-byte vector loop so short matches avoid the
        // wider load and loop bookkeeping.
        if (limit >= 8) {
            const difference = loadWord(span, 0) ^ loadWord(source.block[position + length ..], 0);
            if (difference != 0)
                return finishMatch(length + (@as(usize, @ctz(difference)) >> 3), absolute - candidate);
            offset = 8;
            if (limit >= 16) {
                const second = loadWord(span, 8) ^ loadWord(source.block[position + length ..], 8);
                if (second != 0)
                    return finishMatch(length + 8 + (@as(usize, @ctz(second)) >> 3), absolute - candidate);
                offset = 16;
            }
        }
        while (offset + 32 <= limit) : (offset += 32) {
            const left: @Vector(32, u8) = span[offset..][0..32].*;
            const right: @Vector(32, u8) = source.block[position + length + offset ..][0..32].*;
            // A direct bool-vector bitcast lowers to vpcmpeqb/vpmovmskb/tzcnt;
            // std.simd.firstTrue lowers to a portable iota/blend/min reduction.
            const mismatches: u32 = @bitCast(left != right);
            if (mismatches != 0)
                return finishMatch(length + offset + @as(usize, @ctz(mismatches)), absolute - candidate);
        }
        while (offset < limit) : (offset += 1)
            if (span[offset] != source.block[position + length + offset]) return finishMatch(length + offset, absolute - candidate);
        length += limit;
    }
    return finishMatch(length, absolute - candidate);
}

inline fn matchAtBlock(block: []const u8, position: usize, candidate: usize, absolute: usize) Match {
    var length: usize = 0;
    const maximum = block.len - position;
    while (length < maximum) {
        const limit = maximum - length;
        var offset: usize = 0;
        if (limit >= 8) {
            const difference = loadWord(block, candidate + length) ^ loadWord(block, position + length);
            if (difference != 0)
                return finishMatch(length + (@as(usize, @ctz(difference)) >> 3), absolute - candidate);
            offset = 8;
            if (limit >= 16) {
                const second = loadWord(block, candidate + length + 8) ^ loadWord(block, position + length + 8);
                if (second != 0)
                    return finishMatch(length + 8 + (@as(usize, @ctz(second)) >> 3), absolute - candidate);
                offset = 16;
            }
        }
        while (offset + 32 <= limit) : (offset += 32) {
            const left: @Vector(32, u8) = block[candidate + length + offset ..][0..32].*;
            const right: @Vector(32, u8) = block[position + length + offset ..][0..32].*;
            const mismatches: u32 = @bitCast(left != right);
            if (mismatches != 0)
                return finishMatch(length + offset + @as(usize, @ctz(mismatches)), absolute - candidate);
        }
        while (offset < limit) : (offset += 1)
            if (block[candidate + length + offset] != block[position + length + offset]) return finishMatch(length + offset, absolute - candidate);
        length += limit;
    }
    return finishMatch(length, absolute - candidate);
}

fn finishMatch(length: usize, distance: usize) Match {
    return if (length >= minimum_match) .{ .length = length, .distance = distance } else .{};
}

test {
    _ = @import("match_length_tests.zig");
}
