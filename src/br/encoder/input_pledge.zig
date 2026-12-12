//! Plaintext size admission shared by Brotli's stream encoders.
const core = @import("../../core.zig");
const Count = core.StreamCount;

pub fn validateOptions(options: anytype) error{ InvalidBlockPlan, IntegerOverflow }!void {
    if (options.expected_input_len) |expected| {
        if (expected > options.max_input_len) return error.InvalidBlockPlan;
        _ = try core.stream_count.add(options.stream_offset, expected);
    }
}

pub fn admit(options: anytype, total: Count) error{ OutputLimitExceeded, SizeMismatch }!void {
    if (total > options.max_input_len) return error.OutputLimitExceeded;
    if (options.expected_input_len) |expected|
        if (total > expected) return error.SizeMismatch;
}

pub fn checkComplete(options: anytype, total: Count) error{SizeMismatch}!void {
    if (options.expected_input_len) |expected|
        if (total != expected) return error.SizeMismatch;
}
