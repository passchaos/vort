//! Positions of the active DEFLATE payload units.
const Count = @import("../../core.zig").StreamCount;
const position = @import("block_boundary_position.zig");

pub const DecodeMark = union(enum) {
    stored: struct {
        next: position.Position,
        remaining: usize,
    },
    symbol: struct {
        /// Compressed and decoded positions at the beginning of the literal
        /// or length/distance pair.
        start: position.Position,
        bits_read: u7,
        emitted: usize,
    },

    pub fn inWrapper(self: DecodeMark, raw_input: Count, raw_output: Count, wrapper_input: Count, wrapper_output: Count) DecodeMark {
        return switch (self) {
            .stored => |block| .{ .stored = .{
                .next = position.inWrapper(block.next, raw_input, wrapper_input, wrapper_output),
                .remaining = block.remaining,
            } },
            .symbol => |symbol| .{ .symbol = .{
                .start = position.inWrapper(
                    symbol.start,
                    raw_input,
                    wrapper_input,
                    wrapper_output - (raw_output - symbol.start.decoded_offset),
                ),
                .bits_read = symbol.bits_read,
                .emitted = symbol.emitted,
            } },
        };
    }
};
