//! Checked bridge to the separately compiled wide10 payload. Keep the caller's
//! progress and distance-ring addresses inside Zig; publish local object state
//! on every return so codec failures retain the reference decoder's progress.
const abi = @import("wide10_abi.zig");
const types = @import("decode_types.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;
const LiteralLookup = @import("../../huffman.zig").PackedLookup(10);
const builtin = @import("builtin");

extern fn vort_br_decode_wide10(request: *anyopaque) callconv(.c) c_int;
extern fn vort_br_decode_wide10_layout() callconv(.c) *const abi.Layout;

pub fn decode(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: []const LiteralLookup,
) types.Error!void {
    if (literal_lookups.len < header.literal_tree_count) return error.InvalidStreamState;
    return decodePrepared(reader, output, written, meta_block_end, last_distances, window_bits, header, literal_lookups.ptr);
}

/// The prepared caller has one lookup for every validated literal tree. Keep
/// its existing runtime ABI: the count comes from the same prepared header.
pub const decodePrepared = if (builtin.target.cpu.arch.isWasm()) decodePreparedPortable else decodePreparedNative;

noinline fn decodePreparedNative(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: [*]const LiteralLookup,
) align(64) types.Error!void {
    return @call(.always_inline, decodePreparedCore, .{ reader, output, written, meta_block_end, last_distances, window_bits, header, literal_lookups });
}

noinline fn decodePreparedPortable(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: [*]const LiteralLookup,
) types.Error!void {
    return @call(.always_inline, decodePreparedCore, .{ reader, output, written, meta_block_end, last_distances, window_bits, header, literal_lookups });
}

inline fn decodePreparedCore(
    reader: *FastReader,
    output: []u8,
    written: *usize,
    meta_block_end: usize,
    last_distances: *[4]usize,
    window_bits: u5,
    header: *types.MinimalCompressedHeader,
    literal_lookups: [*]const LiteralLookup,
) types.Error!void {
    if (!abi.layoutMatches(vort_br_decode_wide10_layout())) return error.InvalidStreamState;
    var object_reader = reader.*;
    var object_written = written.*;
    var object_last_distances = last_distances.*;
    defer {
        reader.* = object_reader;
        written.* = object_written;
        last_distances.* = object_last_distances;
    }
    var request = abi.makeRequest(&object_reader, output, &object_written, meta_block_end, &object_last_distances, window_bits, header, literal_lookups[0..header.literal_tree_count]);
    return abi.toError(@enumFromInt(vort_br_decode_wide10(&request)));
}
