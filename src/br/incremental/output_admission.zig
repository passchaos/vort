//! Output budget updates for a paused Brotli decoder.
const count = @import("../../core.zig").stream_count;
const Count = count.Counter;

pub const Limits = struct {
    max_output_len: ?Count = null,
    max_total_output_len: ?Count = null,
};

pub const Failure = struct {
    /// Plaintext length needed in this stream, through the refused block or pledge.
    required_output_len: Count,
    /// Includes all previously completed streams in this operation.
    required_total_output_len: Count,

    pub fn init(prior: Count, required: Count) error{IntegerOverflow}!Failure {
        return .{ .required_output_len = required, .required_total_output_len = try count.add(prior, required) };
    }

    pub fn apply(self: Failure, options: anytype, limits: Limits) error{OutputLimitExceeded}!void {
        const stream_max = limits.max_output_len orelse options.max_output_len;
        const total_max = limits.max_total_output_len orelse options.max_total_output_len;
        if (self.required_output_len > stream_max or self.required_total_output_len > total_max)
            return error.OutputLimitExceeded;
        options.max_output_len = stream_max;
        options.max_total_output_len = total_max;
    }
};
