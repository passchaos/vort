//! Structural checks shared by trusted zlib and gzip member checkpoints.
const core = @import("../../../core.zig");

pub fn validate(checkpoint: anytype, min_member_len: core.StreamCount) error{InvalidStreamState}!void {
    if (checkpoint.member_count == 0 or checkpoint.member_output > checkpoint.output_written or
        checkpoint.member_offset > checkpoint.input_read or checkpoint.input_read - checkpoint.member_offset < min_member_len or
        (checkpoint.member_count == 1 and (checkpoint.member_offset != 0 or checkpoint.member_output != checkpoint.output_written)) or
        checkpoint.member_count - 1 > checkpoint.member_offset / min_member_len)
        return error.InvalidStreamState;
}
