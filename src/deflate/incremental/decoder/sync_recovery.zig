//! Full-flush recovery across already accepted bits and fresh input.
const std = @import("std");
const core = @import("../../../core.zig");
const count = core.stream_count;
const sync = @import("../../sync.zig");
const step_borrows = @import("step_borrows.zig");

pub const Result = struct {
    /// Bytes consumed from this call's slice. Bytes already accepted by the
    /// decoder are scanned without counting them again.
    input_read: usize,
    /// The decoder is positioned after the full-flush marker and can step.
    found: bool,
};

pub fn advance(raw: anytype, receiver: []const u8, total_input: core.StreamCount, input: []const u8) core.Error!Result {
    if (raw.input_finished or raw.phase == .done) return error.InvalidStreamState;
    try step_borrows.validate(receiver, input, &.{}, raw.history);

    var bytes: [8]u8 = undefined;
    const retained = bufferedBytes(raw, &bytes);
    var matched = raw.sync_matched;
    const buffered_read = sync.scanPrefix(&matched, retained);
    const available = count.bounded(std.math.maxInt(core.StreamCount) - @max(total_input, raw.total_input), input.len);
    const input_read = sync.scanPrefix(&matched, input[0..available]);
    if (matched == sync.marker.len) {
        const suffix = retained[buffered_read..];
        try raw.resumeAfterSync(input_read);
        // The marker can end inside a bulk Huffman refill. The bytes after it
        // are still owned by the decoder and form the next block's prefix.
        var prefix: [8]u8 = @splat(0);
        @memcpy(prefix[0..suffix.len], suffix);
        raw.bit_buffer = std.mem.readInt(u64, &prefix, .little);
        raw.bit_count = @intCast(suffix.len * 8);
        return .{ .input_read = input_read, .found = true };
    }
    if (available != input.len) return error.IntegerOverflow;

    raw.total_input += count.fromLocal(input_read);
    raw.bit_buffer = 0;
    raw.bit_count = 0;
    raw.sync_matched = matched;
    raw.phase = .sync;
    return .{ .input_read = input_read, .found = false };
}

/// Copy bytes already accepted beyond a recovered final block. Keep the
/// reservoir intact so the final EOB bit position stays exact.
pub fn copyBufferedPrefix(raw: anytype, output: []u8, received: *usize) void {
    const len = @min(@as(usize, raw.bit_count / 8), output.len);
    if (received.* >= len) return;
    var bytes: [8]u8 = undefined;
    const retained = bufferedBytes(raw, &bytes);
    @memcpy(output[received.*..len], retained[received.*..len]);
    received.* = len;
}

fn bufferedBytes(raw: anytype, bytes: *[8]u8) []const u8 {
    std.mem.writeInt(u64, bytes, raw.bit_buffer >> (raw.bit_count % 8), .little);
    return bytes[0 .. raw.bit_count / 8];
}
