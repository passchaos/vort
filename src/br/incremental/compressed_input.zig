//! Shared compressed input ceilings for the progressive Brotli facades.
const std = @import("std");
const count = @import("../../core.zig").stream_count;
const Count = count.Counter;
const maximum = std.math.maxInt(Count);

pub fn window(options: anytype, previous: Count, accepted: Count, offered: []const u8) error{ SizeMismatch, OutputLimitExceeded, IntegerOverflow }![]const u8 {
    if (options.allow_trailing_data) {
        const pledged = options.expected_compressed_len orelse maximum;
        if (accepted > pledged) return error.SizeMismatch;
        if (accepted > options.max_compressed_len) return error.OutputLimitExceeded;
        const cumulative = try count.add(previous, accepted);
        const remaining = @min(pledged - accepted, options.max_compressed_len - accepted, maximum - cumulative);
        return offered[0..count.bounded(remaining, offered.len)];
    }

    if (options.expected_compressed_len) |expected| {
        if (accepted > expected or count.fromLocal(offered.len) > expected - accepted) return error.SizeMismatch;
    }
    const end = try count.addLocal(accepted, offered.len);
    _ = try count.add(previous, end);
    if (end > options.max_compressed_len) return error.OutputLimitExceeded;
    return offered;
}

pub fn checkComplete(expected: ?Count, actual: Count) error{SizeMismatch}!void {
    if (expected) |size| {
        if (size != actual) return error.SizeMismatch;
    }
}

pub fn checkPrefixRoom(options: anytype, previous: Count, accepted: Count) error{ OutputLimitExceeded, IntegerOverflow }!void {
    if (!options.allow_trailing_data) return;
    if (options.max_compressed_len != maximum and accepted == options.max_compressed_len) return error.OutputLimitExceeded;
    if (accepted == maximum - previous) return error.IntegerOverflow;
}
