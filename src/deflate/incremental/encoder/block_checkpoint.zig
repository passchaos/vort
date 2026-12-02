//! Only unpublished bytes are rolled back. Heap capacities remain owned, while
//! a failed indexed block reseeds from unchanged caller history on its retry.
const std = @import("std");
const bitstream = @import("../../../bitstream.zig");
const core = @import("../../../core.zig");
const rolling = @import("match_finder/rolling_hash.zig");

pub const Wire = struct {
    bytes_len: usize,
    pending_len: usize,
    scratch: u8,
    bit_index: u3,

    pub fn init(writer: *const bitstream.BitWriter, pending: *const std.ArrayList(u8)) Wire {
        return .{ .bytes_len = writer.bytes.items.len, .pending_len = pending.items.len, .scratch = writer.scratch, .bit_index = writer.bit_index };
    }

    pub fn rollback(self: Wire, writer: *bitstream.BitWriter, pending: *std.ArrayList(u8)) void {
        writer.bytes.items.len = self.bytes_len;
        writer.scratch = self.scratch;
        writer.bit_index = self.bit_index;
        pending.items.len = self.pending_len;
    }
};

pub const Block = struct {
    wire: Wire,
    position: core.StreamCount,
    recent_distance: usize,

    pub fn init(writer: *const bitstream.BitWriter, pending: *const std.ArrayList(u8), matcher: *const rolling.Matcher) Block {
        return .{ .wire = Wire.init(writer, pending), .position = matcher.absolute_position, .recent_distance = matcher.recent_distance };
    }

    pub fn rollback(self: Block, writer: *bitstream.BitWriter, pending: *std.ArrayList(u8), matcher: *rolling.Matcher, tokens: *std.ArrayList(@import("../../../lz77.zig").Token)) void {
        self.wire.rollback(writer, pending);
        matcher.rollbackFailedBlock(self.position, self.recent_distance);
        tokens.clearRetainingCapacity();
    }
};
