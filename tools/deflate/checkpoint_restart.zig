const std = @import("std");
const codec = @import("codec");
const reference = @import("checkpoint_reference.zig");
const Raw = codec.RawDeflateIncrementalFixedLiteralDecoder;
const sentinel: u8 = 0xa5;

pub fn verify(a: std.mem.Allocator, decoder: anytype, wire: []const u8, plain: []const u8, at: codec.BlockBoundaryPosition, final_eob_bits: usize) !void {
    const written: usize = @intCast(at.decoded_offset);
    const saved = try a.alloc(u8, Raw.required_history_len);
    defer a.free(saved);
    const point = try decoder.captureBlockRestart(saved);
    if (!std.meta.eql(point.position, at) or point.window_size != Raw.required_history_len or point.max_distance != point.window_size or
        !std.mem.eql(u8, point.history, plain[written -| point.max_distance..written]))
        return error.RestartCaptureMismatch;

    const output = try a.alloc(u8, plain.len - written + 1);
    defer a.free(output);
    const byte_offset: usize = @intCast(at.compressed_byte_offset);
    try reference.verifyRestart(wire, byte_offset, at.compressed_bit_offset, point.history, plain[written..], output);
    @memset(output, sentinel);

    const history = try a.alloc(u8, Raw.required_history_len);
    defer a.free(history);
    var restored = try Raw.initWithHistory(.{}, history);
    const initial_byte = if (at.compressed_bit_offset == 0) null else wire[byte_offset];
    const next = try restored.restartAtBlockBoundary(point, initial_byte, .{
        .max_output_len = plain.len,
        .expected_output_len = plain.len,
        .allow_trailing_data = true,
    });
    if (next != byte_offset + @intFromBool(initial_byte != null) or
        !std.meta.eql(restored.blockBoundaryPosition(), @as(?codec.BlockBoundaryPosition, at))) return error.RestartPositionMismatch;
    const step = try restored.step(wire[@intCast(next)..], output);
    if (step.status != .done or step.progress.output_written != plain.len - written or
        !std.mem.eql(u8, output[0 .. output.len - 1], plain[written..]) or output[output.len - 1] != sentinel)
        return error.RestartPlaintextMismatch;
    try restored.finish();
    const end = restored.blockBoundaryPosition() orelse return error.RestartFinalPositionMismatch;
    if (end.compressed_byte_offset != final_eob_bits / 8 or end.compressed_bit_offset != final_eob_bits % 8 or
        end.decoded_offset != plain.len) return error.RestartFinalPositionMismatch;
}
