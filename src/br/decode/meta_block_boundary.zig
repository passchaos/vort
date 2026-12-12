//! Positions of fully decoded Brotli meta-blocks.
const std = @import("std");
const core = @import("../../core.zig");

pub const Kind = enum { compressed, uncompressed, metadata };

pub const Position = struct {
    /// Byte containing the next bit, relative to the start of the stream.
    compressed_byte_offset: core.StreamCount,
    compressed_bit_offset: u3,
    decoded_offset: core.StreamCount,
    kind: Kind,
    final: bool,
};

/// Account for lookahead without multiplying an absolute byte count by eight.
pub fn fromReservoir(accepted_bytes: core.StreamCount, staged_bits: u8, decoded_offset: core.StreamCount, kind: Kind, final: bool) Position {
    const buffered_bytes = (@as(core.StreamCount, staged_bits) + 7) / 8;
    std.debug.assert(buffered_bytes <= accepted_bytes);
    return .{
        .compressed_byte_offset = accepted_bytes - buffered_bytes,
        .compressed_bit_offset = @as(u3, 0) -% @as(u3, @truncate(staged_bits)),
        .decoded_offset = decoded_offset,
        .kind = kind,
        .final = final,
    };
}

test "Brotli source meta-block contracts retain wide bit positions without scaling byte counts" {
    const accepted = std.math.maxInt(core.StreamCount);
    try std.testing.expectEqual(Position{
        .compressed_byte_offset = accepted - 2,
        .compressed_bit_offset = 7,
        .decoded_offset = 1 << 35,
        .kind = .compressed,
        .final = true,
    }, fromReservoir(accepted, 9, 1 << 35, .compressed, true));
}
