//! Estimate the joint frequency of short literals and short matches from the
//! two prepared FSE distributions before selecting the staged segment loop.
const std = @import("std");
const Symbol = @import("../../sequence/predefined.zig").Symbol;

pub fn prefer(literals: []const Symbol, matches: []const Symbol, sequences: usize) bool {
    if (literals.len == 0 or matches.len == 0 or sequences < literals.len + matches.len)
        return false;

    // LL bases 0..15 are exact; the next code covers both 16 and 17. ML
    // bases 3..16 are exact. Every higher code includes a length above 16.
    const long_literals = countAbove(literals, 15);
    const long_matches = countAbove(matches, 16);

    // P(short LL and short ML) >= 1 - P(long LL) - P(long ML).
    // Require at least 52/64, using the two table sizes as denominators.
    // The format bounds each table to 512 slots, including on 32-bit hosts.
    const long_sum = long_literals * matches.len + long_matches * literals.len;
    return long_sum * 64 <= 12 * literals.len * matches.len;
}

fn countAbove(symbols: []const Symbol, comptime limit: u32) usize {
    var count: usize = 0;
    for (symbols) |symbol| count += @intFromBool(symbol.base > limit);
    return count;
}

test "Zstd short copy shape uses slot weight and an inclusive coverage bound" {
    const literal: Symbol = .{ .base = 15, .additional_bits = 0, .next_state = 0, .state_bits = 0 };
    const match: Symbol = .{ .base = 16, .additional_bits = 0, .next_state = 0, .state_bits = 0 };
    const wide_literal: Symbol = .{ .base = 16, .additional_bits = 1, .next_state = 0, .state_bits = 0 };
    const wide_match: Symbol = .{ .base = 17, .additional_bits = 0, .next_state = 0, .state_bits = 0 };
    var literals = [_]Symbol{literal} ** 64;
    var matches = [_]Symbol{match} ** 32;
    try std.testing.expect(!prefer(&literals, &matches, 95));
    try std.testing.expect(prefer(&literals, &matches, 96));
    try std.testing.expect(!prefer(&.{}, &matches, 96));
    try std.testing.expect(!prefer(&literals, &.{}, 96));
    @memset(literals[0..8], wide_literal);
    @memset(matches[0..2], wide_match);
    // 56/64 + 30/32 - 1 == 52/64.
    try std.testing.expect(prefer(&literals, &matches, 96));
    literals[8] = wide_literal;
    try std.testing.expect(!prefer(&literals, &matches, 96));
    literals[8] = literal;
    matches[2] = wide_match;
    try std.testing.expect(!prefer(&literals, &matches, 96));
}
