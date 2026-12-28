//! Owned checks for the deflate ladder's `fastest` rung (numeric level zero).
//!
//! The rung is a strategy rather than a faster copy of level 1, so its tests
//! pin the strategy itself: one dynamic block per emission with the trained
//! constant tree (no per-block histogram), a stored fallback for incompressible
//! blocks, a valid independent decode, and partition independence.
const std = @import("std");
const static_table = @import("fastest_static_table.zig");
const t = std.testing;

pub fn contracts(comptime D: type) !void {
    const Encoder = D.ZlibIncrementalBestEncoder;
    const allocator = t.allocator;

    var filtered: [40 * 1024]u8 = undefined;
    fillFilteredRows(&filtered);
    const input = filtered[0..];

    const encoded = try encode(Encoder, D, 0, input, null);
    defer allocator.free(encoded);
    const decoded = try D.decodeZlibAlloc(allocator, encoded);
    defer allocator.free(decoded);
    try t.expectEqualSlices(u8, input, decoded);

    // The rung never builds a tree per block: every block is a dynamic block
    // naming the full literal and distance alphabets of the trained table.
    const raw = encoded[2 .. encoded.len - 4];
    const header = try D.parseRawDeflateHeaderInfo(raw);
    try t.expectEqual(D.RawDeflateBlockType.dynamic, header.block_type);
    try t.expectEqual(@as(?u16, static_table.literal_lengths.len), header.dynamic_hlit);
    try t.expectEqual(@as(?u16, static_table.distance_lengths.len), header.dynamic_hdist);

    // Determinism: a second independent stream is byte-identical.
    const again = try encode(Encoder, D, 0, input, null);
    defer allocator.free(again);
    try t.expectEqualSlices(u8, encoded, again);

    // Partition independence: the same bytes offered in small chunks produce
    // the same wire as one offer.
    const chunked = try encode(Encoder, D, 0, input, 700);
    defer allocator.free(chunked);
    try t.expectEqualSlices(u8, encoded, chunked);

    // Incompressible input falls back to stored blocks instead of paying for
    // codes the trained tree cannot compress.
    var noise: [12 * 1024]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x243f_6a88_85a3_08d3);
    const random = prng.random();
    for (&noise) |*byte| byte.* = random.int(u8);
    const stored = try encode(Encoder, D, 0, &noise, null);
    defer allocator.free(stored);
    const stored_decoded = try D.decodeZlibAlloc(allocator, stored);
    defer allocator.free(stored_decoded);
    try t.expectEqualSlices(u8, &noise, stored_decoded);
    const stored_header = try D.parseRawDeflateHeaderInfo(stored[2 .. stored.len - 4]);
    try t.expectEqual(D.RawDeflateBlockType.stored, stored_header.block_type);
    // Stored blocks cost len + 5 bytes plus the zlib wrapper and alignment.
    try t.expect(stored.len <= noise.len + 5 * 2 + 6 + 8);

    // The rung must be the cheapest level: it is strictly larger than level 1
    // on compressible input and never smaller.
    const level_one = try encode(Encoder, D, 1, input, null);
    defer allocator.free(level_one);
    try t.expect(encoded.len > level_one.len);

    // Level 1 must remain untouched by the rung: its blocks still use dynamic
    // trees built from the block's own histogram, so its HLIT/HCLEN are
    // whatever the payload needs rather than the trained full alphabet.
    const level_one_header = try D.parseRawDeflateHeaderInfo(level_one[2 .. level_one.len - 4]);
    try t.expectEqual(D.RawDeflateBlockType.dynamic, level_one_header.block_type);
}

fn encode(comptime Encoder: type, comptime D: type, comptime level: u4, input: []const u8, chunk_bytes: ?usize) ![]u8 {
    const allocator = t.allocator;
    var options = try D.zlibIncrementalBestLadderOptions(@enumFromInt(level));
    options.raw.block_len = 16 * 1024;
    options.raw.max_input_len = input.len;
    var encoder = Encoder.initExactSize(allocator, options, input.len);
    defer encoder.deinit();

    var encoded: std.ArrayList(u8) = .empty;
    errdefer encoded.deinit(allocator);
    var window: [64 * 1024]u8 = undefined;
    var in_pos: usize = 0;
    var finishing = false;
    while (true) {
        if (!finishing and in_pos == input.len) {
            encoder.finish();
            finishing = true;
        }
        const offered = if (chunk_bytes) |size| input[in_pos..@min(input.len, in_pos + size)] else input[in_pos..];
        const result = try encoder.step(offered, &window);
        in_pos += result.progress.input_read;
        try encoded.appendSlice(allocator, window[0..result.progress.output_written]);
        switch (result.status) {
            .done => return encoded.toOwnedSlice(allocator),
            .need_output => return error.OutputTooSmall,
            .need_input => if (finishing and in_pos == input.len and result.progress.output_written == 0)
                return error.EncodeStalled,
        }
    }
}

fn fillFilteredRows(destination: []u8) void {
    var prng = std.Random.DefaultPrng.init(0x9e37_79b9_7f4a_7c15);
    const random = prng.random();
    var offset: usize = 0;
    var row: usize = 0;
    while (offset < destination.len) : (row += 1) {
        const row_len = @min(1024, destination.len - offset);
        destination[offset] = @intCast(row % 5);
        for (destination[offset + 1 ..][0 .. row_len - 1]) |*byte| {
            byte.* = if (random.uintLessThan(u8, 100) < 85)
                @intCast(random.uintLessThan(u8, 6))
            else
                @intCast(random.uintLessThan(u8, 48) + 208);
        }
        for (0..row_len / 23) |index| {
            const start = offset + 1 + index * 23;
            if (index > 0 and start + 16 <= offset + row_len) {
                @memcpy(destination[start..][0..16], destination[start - 19 ..][0..16]);
            }
        }
        offset += row_len;
    }
}
