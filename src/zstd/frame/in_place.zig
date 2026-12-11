//! Geometry for a single buffer with compressed bytes at its end.
const std = @import("std");
const count = @import("../../core.zig").stream_count;
const block = @import("block.zig");

pub const Layout = struct {
    decoded_len: usize,
    required_buffer_len: usize,

    /// Additional bytes beyond the decoded length in a suffix-loaded buffer.
    pub fn margin(self: Layout) usize {
        return self.required_buffer_len - self.decoded_len;
    }
};

/// A raw copy can use memmove, and an RLE byte can be read before writing.
/// A compressed block keeps borrowing its payload until the block completes.
pub fn protectedOffset(kind: block.Kind, payload_start: usize, payload_end: usize) usize {
    return if (kind == .compressed) payload_start else payload_end;
}

pub const Geometry = struct {
    minimum_input_start: count.Counter = 0,

    pub fn record(self: *Geometry, output_end: count.Counter, protected_offset: usize) void {
        // Require output_end <= input_start + protected_offset. Reuse the
        // largest such requirement so every block can write in one pass.
        self.minimum_input_start = @max(self.minimum_input_start, output_end -| count.fromLocal(protected_offset));
    }

    pub fn layout(self: Geometry, input_len: usize, decoded: count.Counter) error{IntegerOverflow}!Layout {
        const decoded_len = try count.toLocal(decoded);
        const input_end = try count.toLocal(try count.addLocal(self.minimum_input_start, input_len));
        return .{ .decoded_len = decoded_len, .required_buffer_len = @max(decoded_len, input_end) };
    }
};

test "Zstd in-place geometry checks the local buffer width" {
    const t = std.testing;
    const boundary: count.Counter = @as(count.Counter, 1) << 32;
    var geometry: Geometry = .{};
    // A compressed block must keep its own payload alive, even if writing its
    // last output byte requires crossing the 32-bit local address range.
    geometry.record(boundary + 3, 3);
    if (@bitSizeOf(usize) == 32) {
        try t.expectError(error.IntegerOverflow, geometry.layout(9, boundary + 3));
    } else {
        const measured = try geometry.layout(9, boundary + 3);
        try t.expectEqual(@as(usize, 6), measured.margin());
        try t.expectEqual(@as(count.Counter, boundary + 9), count.fromLocal(measured.required_buffer_len));
    }
}
