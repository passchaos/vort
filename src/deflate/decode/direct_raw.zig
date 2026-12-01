//! Direct borrowed raw-DEFLATE spans. Admission covers the full descriptor
//! table, every source span and the dictionary before caller output changes.
const std = @import("std");
const bitstream = @import("../../bitstream.zig");
const borrows = @import("direct_borrows.zig");

pub fn decode(comptime Codec: type, comptime inflate: anytype, chunks: []const []const u8, dictionary: []const u8, output: []u8) Codec.Error!Codec.DecodeResult {
    _ = try borrows.descriptorBytes(chunks);
    var total: usize = 0;
    var single: ?[]const u8 = null;
    var nonempty: usize = 0;
    for (chunks) |chunk| {
        total = std.math.add(usize, total, chunk.len) catch return error.IntegerOverflow;
        if (chunk.len != 0) {
            single = chunk;
            nonempty += 1;
        }
    }
    if (total == 0) return error.TruncatedFrame;
    var reader = try bitstream.ChunkedSpanBitReader.initAtKnownTotal(chunks, 0, total);
    try borrows.validateKnownTotal(chunks, total, dictionary, output);
    if (nonempty == 1) return Codec.decodeRawAutoWithDictionary(single.?, dictionary, output);
    return inflate(&reader, 0, dictionary, output);
}
