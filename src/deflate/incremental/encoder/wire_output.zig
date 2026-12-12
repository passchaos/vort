//! Consume only complete wire bytes, giving copied and borrowed drains the
//! same counter and lifetime rules.
const std = @import("std");
const count = @import("../../../core.zig").stream_count;
const borrows = @import("step_borrows.zig");
const resources = @import("wrapper_resources.zig");

pub inline fn pendingLen(encoder: anytype) usize {
    return encoder.pending.items.len - encoder.pending_offset;
}

pub inline fn consume(encoder: anytype, n: usize) error{IntegerOverflow}![]const u8 {
    const wrapped = @hasField(@TypeOf(encoder.*), "stream_output");
    const next_total = try count.addLocal(encoder.total_output, n);
    const next_stream = if (wrapped) try count.addLocal(encoder.stream_output, n) else 0;
    const bytes = encoder.pending.items[encoder.pending_offset..][0..n];
    encoder.pending_offset += n;
    encoder.total_output = next_total;
    if (wrapped) encoder.stream_output = next_stream;
    if (encoder.pending_offset == encoder.pending.items.len) {
        // Keep the borrowed bytes readable until the next mutating call.
        encoder.pending.items.len = 0;
        encoder.pending_offset = 0;
    }
    return bytes;
}

pub fn wrappedPendingLen(encoder: anytype) usize {
    return pendingLen(encoder) +| pendingLen(&encoder.raw);
}

pub fn takeWrapped(encoder: anytype, limit: usize) @TypeOf(encoder.*).Error![]const u8 {
    const wrapper_len = pendingLen(encoder);
    const available = if (wrapper_len != 0) wrapper_len else pendingLen(&encoder.raw);
    const n = if (limit == 0) available else @min(limit, available);
    if (n == 0) return &.{};
    if (@hasField(@TypeOf(encoder.*), "member_count")) {
        _ = try count.addLocal(encoder.member_count, 1);
    } else _ = try count.addLocal(encoder.stream_count, 1);
    try borrows.validate(encoder, &.{}, &.{});
    try resources.begin(encoder, &.{}, &.{});
    if (wrapper_len != 0) return consume(encoder, n);

    const total = try count.addLocal(encoder.total_output, n);
    const cumulative = try count.addLocal(encoder.stream_output, n);
    const bytes = try consume(&encoder.raw, n);
    encoder.total_output = total;
    encoder.stream_output = cumulative;
    return bytes;
}
