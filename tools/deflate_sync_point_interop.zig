//! Public Deflate sync-point positions compared with zlib's inflateSyncPoint.
const std = @import("std");
const vort = @import("vort");
const zlib = @import("zlib");

const prefix = "prefix prefix prefix prefix prefix prefix";
const tail = "tail";
const plain = prefix ++ tail;
const marker = "\x00\x00\xff\xff";
const Raw = vort.RawDeflateIncrementalFixedLiteralDecoder;
const Zlib = vort.ZlibIncrementalDecoder;
const Gzip = vort.GzipIncrementalDecoder;

pub const Receipt = struct { fixtures: usize = 0, splits: usize = 0 };

fn require(ok: bool) !void {
    if (!ok) return error.SyncPointInteropMismatch;
}

pub fn verify() !Receipt {
    var receipt: Receipt = .{};
    const cases = .{ .{ Raw, -15 }, .{ Zlib, 15 }, .{ Gzip, 31 } };
    inline for (cases) |case| {
        for ([_]c_int{ zlib.Z_SYNC_FLUSH, zlib.Z_FULL_FLUSH }) |flush| {
            receipt.splits += try verifyFixture(case[0], case[1], flush);
            receipt.fixtures += 1;
        }
    }
    return receipt;
}

fn init(comptime D: type, history: []u8) !D {
    return if (D == Raw) D.initWithHistory(.{}, history) else D.init(.{}, history);
}

fn verifyFixture(comptime D: type, bits: c_int, flush: c_int) !usize {
    var compressed: [256]u8 = undefined;
    var encoder = std.mem.zeroes(zlib.z_stream);
    try require(zlib.deflateInit2_(&encoder, 6, zlib.Z_DEFLATED, bits, 8, zlib.Z_DEFAULT_STRATEGY, zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) == zlib.Z_OK);
    defer _ = zlib.deflateEnd(&encoder);
    encoder.next_in = @constCast(prefix.ptr);
    encoder.avail_in = prefix.len;
    encoder.next_out = &compressed;
    encoder.avail_out = compressed.len;
    try require(zlib.deflate(&encoder, flush) == zlib.Z_OK and encoder.avail_in == 0);
    const flush_end: usize = @intCast(encoder.total_out);
    try require(flush_end >= marker.len and std.mem.endsWith(u8, compressed[0..flush_end], marker));
    const point_offset = flush_end - marker.len;
    encoder.next_in = @constCast(tail.ptr);
    encoder.avail_in = tail.len;
    try require(zlib.deflate(&encoder, zlib.Z_FINISH) == zlib.Z_STREAM_END);
    const wire = compressed[0..@intCast(encoder.total_out)];

    var history: [32 * 1024]u8 = undefined;
    for (0..flush_end + 1) |split| {
        const reference = try referencePoint(bits, wire, split);
        try require(reference == (split == point_offset));
        var decoder = try init(D, &history);
        var output: [plain.len + 1]u8 = undefined;
        const before = try decoder.step(wire[0..split], &output);
        try require(before.progress.input_read == split and decoder.atSyncPoint() == reference);
        if (reference) {
            const point = decoder.syncPointPosition() orelse return error.SyncPointInteropMismatch;
            try require(point.compressed_byte_offset == point_offset and point.compressed_bit_offset == 0 and point.decoded_offset == prefix.len);
        }
        const remaining = try decoder.step(wire[split..], output[before.progress.output_written..]);
        try require(remaining.status == .done and remaining.progress.input_read == wire.len - split and
            before.progress.output_written + remaining.progress.output_written == plain.len and
            std.mem.eql(u8, plain, output[0..plain.len]));
        try decoder.finish();
    }

    var active = try init(D, &history);
    var output: [plain.len + 1]u8 = undefined;
    const stopped = try active.stepToSyncPoint(wire, &output);
    try require(stopped.status == .need_input and !stopped.block_boundary and
        stopped.progress.input_read == point_offset and stopped.progress.output_written == prefix.len and
        active.atSyncPoint() and std.mem.eql(u8, prefix, output[0..prefix.len]));
    return flush_end + 1;
}

fn referencePoint(bits: c_int, wire: []const u8, split: usize) !bool {
    var decoder = std.mem.zeroes(zlib.z_stream);
    try require(zlib.inflateInit2_(&decoder, bits, zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) == zlib.Z_OK);
    defer _ = zlib.inflateEnd(&decoder);
    var output: [plain.len + 1]u8 = undefined;
    decoder.next_in = @constCast(wire.ptr);
    decoder.avail_in = @intCast(split);
    decoder.next_out = &output;
    decoder.avail_out = output.len;
    const status = zlib.inflate(&decoder, zlib.Z_NO_FLUSH);
    try require((status == zlib.Z_OK or status == zlib.Z_BUF_ERROR) and decoder.total_in == split);
    const point = zlib.inflateSyncPoint(&decoder);
    try require(point == 0 or point == 1);
    if (point == 1) try require(decoder.total_out == prefix.len);
    decoder.next_in = @constCast(wire[split..].ptr);
    decoder.avail_in = @intCast(wire.len - split);
    try require(zlib.inflate(&decoder, zlib.Z_FINISH) == zlib.Z_STREAM_END and decoder.total_out == plain.len);
    try require(std.mem.eql(u8, output[0..plain.len], plain) and zlib.inflateSyncPoint(&decoder) == 0);
    return point == 1;
}
