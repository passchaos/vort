//! Copy the sliding history through the last byte delivered to the caller.
const std = @import("std");
const core = @import("../../../core.zig");
const rolling = @import("../../semantic/rolling_window.zig");
const borrows = @import("step_borrows.zig");
const overlaps = @import("../../decoder/output_alias.zig").overlaps;

pub fn len(raw: anytype) usize {
    return if (raw.phase == .fast_dynamic_block)
        @min(raw.history.len, raw.semantic_delivered)
    else
        raw.history_len;
}

pub fn copyRaw(raw: anytype, output: []u8) core.Error![]u8 {
    const saved = try prepare(raw, std.mem.asBytes(raw), output, len(raw));
    copyTail(raw, saved);
    return saved;
}

pub fn copyWrapper(wrapper: anytype, owner: anytype, output: []u8) core.Error![]u8 {
    const saved = try prepare(&wrapper.raw, std.mem.asBytes(owner), output, len(&wrapper.raw));
    try validateWrapperDictionaries(wrapper, owner, saved);
    copyTail(&wrapper.raw, saved);
    return saved;
}

pub fn prepare(raw: anytype, receiver: []const u8, output: []u8, history_len: usize) core.Error![]u8 {
    if (output.len < history_len) return error.OutputTooSmall;
    const saved = output[0..history_len];
    if (!try borrows.rawAdmission(receiver, raw, &.{}, saved) or overlaps(saved, raw.semantic_scratch))
        return error.InvalidBlockPlan;
    return saved;
}

pub fn validateWrapperDictionaries(wrapper: anytype, owner: anytype, saved: []const u8) core.Error!void {
    const receiver = std.mem.asBytes(owner);
    const history = wrapper.raw.history;
    // The autodetector retains its zlib configuration even in gzip mode.
    if (comptime @hasField(@TypeOf(owner.*), "configured_dictionary"))
        try owner.configured_dictionary.validate(receiver, history, saved);
    if (comptime @hasField(@TypeOf(wrapper.*), "dictionary_available")) {
        if (wrapper.dictionary_available)
            try borrows.validateDictionary(receiver, history, saved, wrapper.dictionary);
        if (wrapper.dictionaries) |set|
            try borrows.validateSet(receiver, history, saved, set);
    }
}

/// The caller supplies an admitted output span of at most len(raw) bytes.
pub fn copyTail(raw: anytype, output: []u8) void {
    if (output.len == 0) return;
    if (raw.phase == .fast_dynamic_block) {
        const window: rolling.Window = .{
            .storage = raw.semantic_scratch,
            .base = raw.semantic_prefix_start,
            .prefix_len = raw.semantic_prefix_len,
            .output_limit = raw.semantic_delivered,
        };
        window.drain(raw.semantic_delivered - output.len, output);
        return;
    }

    const start = if (raw.history_pos >= output.len)
        raw.history_pos - output.len
    else
        raw.history.len - (output.len - raw.history_pos);
    const first = @min(output.len, raw.history.len - start);
    @memcpy(output[0..first], raw.history[start..][0..first]);
    @memcpy(output[first..], raw.history[0 .. output.len - first]);
}
