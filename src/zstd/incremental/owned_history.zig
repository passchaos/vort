//! Output retained by the incremental decoder when the caller supplies no history buffer.
const std = @import("std");
const core = @import("../../core.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const match_copy = @import("../sequence/match_copy.zig");

/// The existing allocator reserves min(old_len + bytes.len, limit) before
/// publication. Storage grows linearly until the logical window first fills.
pub fn append(
    history: *std.ArrayList(u8),
    oldest: *usize,
    limit: core.StreamCount,
    bytes: []const u8,
) core.Error!void {
    if (bytes.len == 0 or limit == 0) return;
    if (bytes.len >= limit) {
        const window = try core.stream_count.toLocal(limit);
        history.clearRetainingCapacity();
        history.appendSliceAssumeCapacity(bytes[bytes.len - window ..]);
        oldest.* = 0;
        return;
    }
    if (try core.stream_count.addLocal(history.items.len, bytes.len) <= limit) {
        std.debug.assert(oldest.* == 0);
        history.appendSliceAssumeCapacity(bytes);
        return;
    }

    // On this path the full logical window has already been reserved. Before
    // the first wrap its unwritten suffix follows the initialized prefix.
    const window = try core.stream_count.toLocal(limit);
    var ring: history_workspace.Binding = .{
        .storage = history.allocatedSlice()[0..window],
        .limit = window,
        .len = history.items.len,
        .head = if (history.items.len == window) oldest.* else history.items.len,
    };
    ring.append(bytes);
    history.items.len = ring.len;
    oldest.* = ring.head;
}

/// The dictionary, when present, was seeded into this same history. A single
/// match may start in either physical history span and continue in the output
/// produced since step_start, including its own overlapping expansion.
pub fn copyWrappedMatch(
    history: []u8,
    oldest: usize,
    output: []u8,
    written: *usize,
    step_start: usize,
    distance: usize,
    length: usize,
) core.Error!void {
    std.debug.assert(oldest != 0 and oldest < history.len);
    if (step_start > written.*) return error.CorruptFrame;
    const current = written.* - step_start;
    const available = std.math.add(usize, history.len, current) catch return error.IntegerOverflow;
    if (distance == 0 or distance > available) return error.InvalidMatch;
    if (length > output.len - written.*) return error.OutputTooSmall;
    var left = length;
    if (distance > current) {
        const back = distance - current;
        const seed = @min(back, left);
        const ring: history_workspace.Binding = .{
            .storage = history,
            .limit = history.len,
            .len = history.len,
            .head = oldest,
        };
        try ring.copyBack(back, output[written.*..][0..seed]);
        written.* += seed;
        left -= seed;
    }
    if (left != 0) match_copy.append(output, written, written.* - distance, left);
}

test "Zstd incremental owned history preserves circular suffix and match boundaries" {
    try @import("owned_history_tests.zig").contracts(append, copyWrappedMatch);
}
