const std = @import("std");
const fast_decode = @import("fast_decode.zig");
const fast_stream = @import("incremental/fast_stream.zig");
const match_copy = @import("match_copy.zig");
const static_dictionary = @import("static_dictionary.zig");

const allocator = std.testing.allocator;

pub fn run(comptime B: type) !void {
    try testMatchCopyPrimitives();
    try testStaticDictionaryTransformDirect();
    try testLitEntryLowByteAndX2Heuristics();
    try testWholeAndStreamingDifferential(B);
    try testStreamingRingWrapAndResetReuse(B);
    try testRawSharedDictionaryWholeAndStreaming(B);
    try testCompactStreamTablesMode(B);
    try testHostileAndBoundaryErrors(B);
}

pub fn testMatchCopyPrimitives() !void {
    // fillByte across tiny, medium, and ERMSB lengths with trailing sentinel check.
    var buf: [512]u8 = undefined;
    const lengths = [_]usize{ 0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 255, 300 };
    for (lengths) |len| {
        @memset(&buf, 0xaa);
        match_copy.fillByte(buf[0..len], 0x5c);
        for (buf[0..len]) |b| try std.testing.expectEqual(@as(u8, 0x5c), b);
        try std.testing.expectEqual(@as(u8, 0xaa), buf[len]);
    }

    // copyBytesFast across tiny, SIMD, and ERMSB sizes.
    const big_len: usize = 20000;
    const src = try allocator.alloc(u8, big_len);
    defer allocator.free(src);
    const dst = try allocator.alloc(u8, big_len + 1);
    defer allocator.free(dst);
    for (src, 0..) |*b, i| b.* = @truncate((i *% 131) ^ (i >> 3));

    const copy_lens = [_]usize{ 0, 1, 2, 3, 4, 7, 8, 15, 16, 17, 31, 32, 33, 63, 64, 127, 128, 255, 1024, 16383, 16384, big_len };
    for (copy_lens) |len| {
        @memset(dst, 0xee);
        match_copy.copyBytesFast(dst[0..len], src[0..len]);
        try std.testing.expectEqualSlices(u8, src[0..len], dst[0..len]);
        try std.testing.expectEqual(@as(u8, 0xee), dst[len]);
    }

    // appendFast differential against byte-by-byte LZ77 reference across overlapping distances
    // and exact writable_end boundaries (sentinel past writable_end must remain untouched).
    const distances = [_]usize{ 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 64 };
    const match_lens = [_]usize{ 2, 3, 4, 7, 8, 15, 16, 17, 31, 32, 33, 64, 100 };
    const extra_guards = [_]usize{ 0, 1, 7, 15, 16, 31, 32, 64 };
    var actual: [320]u8 = undefined;
    var expected: [320]u8 = undefined;
    for (distances) |dist| {
        for (match_lens) |mlen| {
            for (extra_guards) |guard| {
                const start: usize = 80;
                const writable_end = start + mlen + guard;
                @memset(&actual, 0x77);
                @memset(&expected, 0x77);
                for (0..start) |i| {
                    const v: u8 = @truncate(i *% 37 +% 11);
                    actual[i] = v;
                    expected[i] = v;
                }
                for (0..mlen) |i| expected[start + i] = expected[start + i - dist];

                var written: usize = start;
                match_copy.appendFast(&actual, &written, dist, mlen, writable_end);
                try std.testing.expectEqual(start + mlen, written);
                try std.testing.expectEqualSlices(u8, expected[0 .. start + mlen], actual[0 .. start + mlen]);
                // Bytes at or past writable_end must never be touched.
                for (actual[writable_end..]) |b| try std.testing.expectEqual(@as(u8, 0x77), b);
            }
        }
    }
}

pub fn testStaticDictionaryTransformDirect() !void {
    const word_lens = [_]usize{ 4, 5, 7, 12, 18, 24 };
    var ref_buf: [64]u8 = undefined;
    var direct_buf: [static_dictionary.max_transformed_word_len + 4]u8 = undefined;

    for (word_lens) |wlen| {
        const bits = static_dictionary.sizeBits(wlen).?;
        const max_words: usize = @as(usize, 1) << bits;
        const sample_words = [_]usize{ 0, 1, max_words / 2, max_words - 1 };
        for (sample_words) |widx| {
            for (0..static_dictionary.transform_count) |tidx| {
                const addr = (tidx << bits) | widx;
                const ref = static_dictionary.transform(addr, wlen, &ref_buf).?;

                // Exact-fit output buffer must succeed and not touch trailing sentinel.
                @memset(&direct_buf, 0xdd);
                const n = try static_dictionary.transformDirect(addr, wlen, direct_buf[0..ref.len]);
                try std.testing.expectEqual(ref.len, n);
                try std.testing.expectEqualSlices(u8, ref, direct_buf[0..n]);
                try std.testing.expectEqual(@as(u8, 0xdd), direct_buf[ref.len]);

                // Output 1 byte too short must fail with CorruptFrame without modifying buffer.
                if (ref.len > 0) {
                    @memset(&direct_buf, 0xcc);
                    try std.testing.expectError(
                        error.CorruptFrame,
                        static_dictionary.transformDirect(addr, wlen, direct_buf[0 .. ref.len - 1]),
                    );
                    for (direct_buf[0..ref.len]) |b| try std.testing.expectEqual(@as(u8, 0xcc), b);
                }
            }
        }
    }

    // Invalid lengths and out-of-range transform IDs must return InvalidMatch.
    try std.testing.expectError(error.InvalidMatch, static_dictionary.transformDirect(0, 3, &direct_buf));
    try std.testing.expectError(error.InvalidMatch, static_dictionary.transformDirect(0, 25, &direct_buf));
    const bad_addr = static_dictionary.transform_count << static_dictionary.sizeBits(4).?;
    try std.testing.expectError(error.InvalidMatch, static_dictionary.transformDirect(bad_addr, 4, &direct_buf));
}

pub fn testLitEntryLowByteAndX2Heuristics() !void {
    // Build a 15-bit deep canonical Huffman tree (Fibonacci-like skewed lengths)
    // and verify every direct root entry has low byte == bits <= root_bits and
    // every link entry has low byte > root_bits.
    var lengths: [256]u4 = @splat(0);
    var counts: [16]u16 = @splat(0);
    // 1*2^-1 + 1*2^-2 + ... + 1*2^-14 + 2*2^-15 = 1 (exact complete Kraft sum).
    var sym: usize = 0;
    while (sym < 14) : (sym += 1) {
        const l: u4 = @intCast(sym + 1);
        lengths[sym] = l;
        counts[l] += 1;
    }
    lengths[14] = 15;
    lengths[15] = 15;
    counts[15] = 2;

    inline for (.{ @as(u4, 8), @as(u4, 9) }) |rb| {
        const root_size: usize = @as(usize, 1) << rb;
        var pool: [2048]fast_decode.LitEntry = undefined;
        var used: usize = 0;
        const off = try fast_decode.buildTableFromLengths(
            fast_decode.LitEntry,
            rb,
            256,
            lengths[0..16],
            &counts,
            &pool,
            &used,
            {},
            fast_decode.makeLitDirect,
            fast_decode.makeLitLink,
        );
        const tree: [*]const fast_decode.LitEntry = pool[off..].ptr;
        var saw_link = false;
        for (0..root_size) |i| {
            const e = tree[i];
            const lo: u8 = @truncate(e);
            if ((e & 0xf) <= rb) {
                try std.testing.expectEqual(@as(u8, @intCast(e & 0xf)), lo);
                try std.testing.expect(lo <= rb);
            } else {
                saw_link = true;
                try std.testing.expect(lo > rb);
            }
        }
        try std.testing.expect(saw_link);
        // Skewed tree (1..5 bit mass = 31/32) must trigger X2.
        try std.testing.expect(fast_decode.shouldBuildLitX2(rb, tree));

        // Build X2 table and verify decodeTrivialX2Hot matches decodeTrivialHot
        // bit-for-bit across all 15-bit codes + short codes.
        var x2: [fast_decode.x2_size]fast_decode.LitX2Entry = undefined;
        fast_decode.buildLitX2(rb, tree, &x2);

        var stream_bytes: [256]u8 = undefined;
        for (&stream_bytes, 0..) |*b, idx| b.* = @truncate((idx *% 73) ^ 0xa5);

        const dec_len: usize = 64;
        var out_triv: [dec_len]u8 = undefined;
        var out_x2: [dec_len]u8 = undefined;

        var ip1: [*]const u8 = &stream_bytes;
        var bb1: u64 = std.mem.readInt(u64, stream_bytes[0..8], .little);
        var c1: usize = 0;
        fast_decode.decodeTrivialHot(rb, tree, &out_triv, dec_len, &ip1, &bb1, &c1);

        var ip2: [*]const u8 = &stream_bytes;
        var bb2: u64 = std.mem.readInt(u64, stream_bytes[0..8], .little);
        var c2: usize = 0;
        fast_decode.decodeTrivialX2Hot(rb, &x2, tree, &out_x2, dec_len, &ip2, &bb2, &c2);

        try std.testing.expectEqualSlices(u8, &out_triv, &out_x2);
        try std.testing.expectEqual(
            (@intFromPtr(ip1) - @intFromPtr(&stream_bytes)) * 8 + c1,
            (@intFromPtr(ip2) - @intFromPtr(&stream_bytes)) * 8 + c2,
        );
    }

    // Flat uniform 8-bit tree (256 symbols of length 8): 0 mass <= 5, must NOT trigger X2.
    var flat_lens: [256]u4 = @splat(8);
    var flat_counts: [16]u16 = @splat(0);
    flat_counts[8] = 256;
    var flat_pool: [1024]fast_decode.LitEntry = undefined;
    var flat_used: usize = 0;
    const flat_off = try fast_decode.buildTableFromLengths(
        fast_decode.LitEntry,
        9,
        256,
        &flat_lens,
        &flat_counts,
        &flat_pool,
        &flat_used,
        {},
        fast_decode.makeLitDirect,
        fast_decode.makeLitLink,
    );
    try std.testing.expect(!fast_decode.shouldBuildLitX2(9, flat_pool[flat_off..].ptr));
}

fn decodeOwnedStreamChunks(
    comptime B: type,
    wire: []const u8,
    chunk_size: usize,
    options: B.IncrementalStreamDecoder.Options,
) ![]u8 {
    var decoder = B.IncrementalStreamDecoder.initWithOptions(allocator, options);
    defer decoder.deinit();

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var scratch: [4096]u8 = undefined;

    var pos: usize = 0;
    while (true) {
        const end = @min(wire.len, pos + chunk_size);
        const res = try decoder.step(wire[pos..end], &scratch);
        pos += res.progress.input_read;
        if (res.progress.output_written != 0) try out.appendSlice(allocator, scratch[0..res.progress.output_written]);
        if (res.status == .done) break;
        if (res.progress.input_read == 0 and res.progress.output_written == 0) return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(wire.len, pos);
    return out.toOwnedSlice(allocator);
}

fn decodeBorrowedStreamChunks(
    comptime B: type,
    wire: []const u8,
    chunk_size: usize,
    history_len: usize,
    options: B.IncrementalCopyStreamDecoder.Options,
) ![]u8 {
    const history = try allocator.alloc(u8, history_len);
    defer allocator.free(history);

    var decoder = try allocator.create(B.IncrementalCopyStreamDecoder);
    defer allocator.destroy(decoder);
    decoder.resetInPlace(history, options);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var pos: usize = 0;
    while (true) {
        const end = @min(wire.len, pos + chunk_size);
        const res = try decoder.stepBorrowed(wire[pos..end], history_len);
        pos += res.progress.input_read;
        if (res.output.len != 0) try out.appendSlice(allocator, res.output);
        if (res.status == .done) break;
        if (res.progress.input_read == 0 and res.output.len == 0) return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(wire.len, pos);
    return out.toOwnedSlice(allocator);
}

fn verifyAllDecodersMatch(comptime B: type, plain: []const u8, wire: []const u8) !void {
    // 1. Whole-buffer fast_decode via decodeStreamPrefixIntoWithOptions.
    const whole = try allocator.alloc(u8, plain.len);
    defer allocator.free(whole);
    const pfx = try B.decodeStreamPrefixIntoWithOptions(wire, whole, .{});
    try std.testing.expectEqual(wire.len, pfx.input_read);
    try std.testing.expectEqual(plain.len, pfx.output_written);
    try std.testing.expectEqualSlices(u8, plain, whole);

    // 2. Owned streaming decoder across 1B, 13B, 4 KiB, and 64 KiB chunks.
    inline for (.{ @as(usize, 1), @as(usize, 13), @as(usize, 4096), @as(usize, 65536) }) |cs| {
        const streamed = try decodeOwnedStreamChunks(B, wire, cs, .{});
        defer allocator.free(streamed);
        try std.testing.expectEqualSlices(u8, plain, streamed);
    }

    // 3. Borrowed-output copy decoder across 7B and 64 KiB chunks.
    inline for (.{ @as(usize, 7), @as(usize, 65536) }) |cs| {
        const borrowed = try decodeBorrowedStreamChunks(B, wire, cs, 64 * 1024, .{});
        defer allocator.free(borrowed);
        try std.testing.expectEqualSlices(u8, plain, borrowed);
    }
}

pub fn testWholeAndStreamingDifferential(comptime B: type) !void {
    // Tiny (<= 4 KiB), Small (< 32 KiB), and Large (>= 32 KiB) payloads exercising
    // TinyArena, SmallArena, FullArena9, UTF-8 context, trivial X2, RLE, static dict, and stored.
    const sizes = [_]usize{ 0, 1, 64, 1500, 12 * 1024, 48 * 1024 };
    for (sizes) |sz| {
        const plain = try allocator.alloc(u8, sz);
        defer allocator.free(plain);
        const words = "the quick brown fox jumps over the lazy dog and returns to the house of cards; JSON {\"id\":12345,\"ok\":true}\n";
        for (plain, 0..) |*b, i| {
            b.* = if ((i & 63) < 52) words[i % words.len] else @truncate((i *% 29) ^ (i >> 5));
        }

        const planned = try B.encodePlannedStreamWithOptionsAlloc(allocator, plain, .{ .quality = 6 });
        defer allocator.free(planned);
        try verifyAllDecodersMatch(B, plain, planned);

        const stored = try B.encodeStoredStreamAlloc(allocator, plain);
        defer allocator.free(stored);
        try verifyAllDecodersMatch(B, plain, stored);
    }

    // Static-dictionary encoded payload.
    const prose = "The information about the application and the configuration of the server is available in the documentation and the reference manual for the users. " ** 40;
    const dict_wire = try B.encodePlannedStreamStaticDictionaryAlloc(allocator, prose);
    defer allocator.free(dict_wire);
    try verifyAllDecodersMatch(B, prose, dict_wire);

    // Highly repetitive RLE + overlapping short-distance copy payloads.
    const rle_plain = "Z" ** 2000;
    const rle_wire = try B.encodeRleStreamAlloc(allocator, rle_plain);
    defer allocator.free(rle_wire);
    try verifyAllDecodersMatch(B, rle_plain, rle_wire);

    const large_rle_plain = "Q" ** (16 * 1024);
    const large_rle_wire = try B.encodePlannedStreamAlloc(allocator, large_rle_plain);
    defer allocator.free(large_rle_wire);
    try verifyAllDecodersMatch(B, large_rle_plain, large_rle_wire);

    const alt_wire = try B.encodeAlternatingStreamAlloc(allocator, 'A', 'B', 2000);
    defer allocator.free(alt_wire);
    const alt_plain = try allocator.alloc(u8, 2000);
    defer allocator.free(alt_plain);
    for (alt_plain, 0..) |*b, i| b.* = if ((i & 1) == 0) 'A' else 'B';
    try verifyAllDecodersMatch(B, alt_plain, alt_wire);
}

pub fn testStreamingRingWrapAndResetReuse(comptime B: type) !void {
    // Direct differential check of appendRingWrapped across tight backward-overlap
    // distances (`src > dst` with `src - dst < len`) and `distance == history.len`.
    {
        const ring_len: usize = 1008;
        var got_ring: [ring_len]u8 = undefined;
        var ref_ring: [ring_len]u8 = undefined;
        const ring_dists = [_]usize{ 500, 999, 1000, 1001, 1007, 1008 };
        const ring_lens = [_]usize{ 1, 7, 16, 33, 64, 96, 100, 173 };
        for (ring_dists) |d| {
            for (ring_lens) |clen| {
                const start_pos: usize = 400;
                if (start_pos + clen > ring_len) continue;
                for (&got_ring, 0..) |*b, i| b.* = @truncate((i *% 53 +% 11) ^ (i >> 2));
                @memcpy(&ref_ring, &got_ring);
                var op: usize = start_pos;
                fast_stream.appendRingWrapped(&got_ring, &op, d, clen);
                try std.testing.expectEqual(start_pos + clen, op);
                for (0..clen) |k| {
                    const pos = start_pos + k;
                    const src = if (d <= pos) pos - d else ring_len + pos - d;
                    ref_ring[pos] = ref_ring[src];
                }
                try std.testing.expectEqualSlices(u8, &ref_ring, &got_ring);
            }
        }
    }

    // Force history ring wrap (`distance > ring_pos`) in FastStreamTables.stepBurst
    // by decoding a 48 KiB stream with a 32 KiB borrowed history ring and matches
    // spanning past the 32 KiB boundary.
    const plain = try allocator.alloc(u8, 48 * 1024);
    defer allocator.free(plain);
    for (plain, 0..) |*b, i| {
        const blk = i % 19000;
        b.* = @truncate((blk *% 17 +% 5) ^ (blk >> 4));
    }
    const wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, plain, .{ .quality = 4, .window_bits = 15 });
    defer allocator.free(wire);

    const wrapped = try decodeBorrowedStreamChunks(B, wire, 4096, 32 * 1024, .{});
    defer allocator.free(wrapped);
    try std.testing.expectEqualSlices(u8, plain, wrapped);

    // Reuse a single OwnedCopyDecoder across 3 completely different frames via `.reset()`
    // to verify zero stale state after eliminating the full-struct memset.
    const f1_plain = "First frame: alpha beta gamma delta " ** 60;
    const f2_plain = "Second frame: 0123456789abcdef\n" ** 300;
    const f3_plain = "Third tiny frame!";
    const f1_wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, f1_plain, .{});
    defer allocator.free(f1_wire);
    const f2_wire = try B.encodeStoredStreamAlloc(allocator, f2_plain);
    defer allocator.free(f2_wire);
    const f3_wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, f3_plain, .{});
    defer allocator.free(f3_wire);

    var decoder = B.IncrementalStreamDecoder.initWithOptions(allocator, .{});
    defer decoder.deinit();

    const cases = [_]struct { p: []const u8, w: []const u8 }{
        .{ .p = f1_plain, .w = f1_wire },
        .{ .p = f2_plain, .w = f2_wire },
        .{ .p = f3_plain, .w = f3_wire },
    };
    var scratch: [2048]u8 = undefined;
    for (cases) |c| {
        decoder.reset();
        var got: std.ArrayList(u8) = .empty;
        defer got.deinit(allocator);
        var pos: usize = 0;
        while (true) {
            const end = @min(c.w.len, pos + 512);
            const res = try decoder.step(c.w[pos..end], &scratch);
            pos += res.progress.input_read;
            if (res.progress.output_written != 0) try got.appendSlice(allocator, scratch[0..res.progress.output_written]);
            if (res.status == .done) break;
        }
        try std.testing.expectEqualSlices(u8, c.p, got.items);
    }
}

pub fn testRawSharedDictionaryWholeAndStreaming(comptime B: type) !void {
    const dict_bytes = "shared dictionary prefix: HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n{\"status\":\"ok\",\"items\":[1,2,3]}\r\n" ** 16;
    const plain = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n{\"status\":\"ok\",\"items\":[1,2,3]}\r\nExtra payload body! " ** 20;

    // Single-chunk RAW dictionary fast path.
    const single_prefixes = [_][]const u8{dict_bytes};
    const single_dict = B.SharedDictionary{ .raw_prefixes = &single_prefixes };
    const wire = try B.encodePlannedStreamWithOptionsAlloc(allocator, plain, .{
        .shared_dictionary = single_dict,
    });
    defer allocator.free(wire);

    const whole = try allocator.alloc(u8, plain.len);
    defer allocator.free(whole);
    const pfx = try B.decodeStreamPrefixIntoWithOptions(wire, whole, .{
        .shared_dictionary = single_dict,
    });
    try std.testing.expectEqual(wire.len, pfx.input_read);
    try std.testing.expectEqual(plain.len, pfx.output_written);
    try std.testing.expectEqualSlices(u8, plain, whole);

    const streamed = try decodeOwnedStreamChunks(B, wire, 256, .{
        .decode = .{ .shared_dictionary = single_dict },
    });
    defer allocator.free(streamed);
    try std.testing.expectEqualSlices(u8, plain, streamed);

    // Multi-chunk compound RAW dictionary path (same logical dictionary split in two).
    const mid = dict_bytes.len / 2;
    const compound_prefixes = [_][]const u8{ dict_bytes[0..mid], dict_bytes[mid..] };
    const compound_dict = B.SharedDictionary{ .raw_prefixes = &compound_prefixes };
    @memset(whole, 0);
    const cpfx = try B.decodeStreamPrefixIntoWithOptions(wire, whole, .{
        .shared_dictionary = compound_dict,
    });
    try std.testing.expectEqual(wire.len, cpfx.input_read);
    try std.testing.expectEqualSlices(u8, plain, whole);
}

pub fn testCompactStreamTablesMode(comptime B: type) !void {
    // Verify FastStreamTables works identically in both normal (9,9,8) and
    // compact (8,6,6) root-width configurations.
    const plain = "Compact mode verification payload with varied symbols 0123456789 !@#$%^&*()_+ and repeating phrases.\n" ** 60;
    const wire = try B.encodePlannedStreamAlloc(allocator, plain);
    defer allocator.free(wire);

    var tbl = try allocator.create(fast_stream.FastStreamTables);
    defer allocator.destroy(tbl);

    // Skip window + meta-block header using SafeBitReader to feed parseHeader directly.
    var reader = fast_decode.SafeBitReader.init(wire);
    const win_info = try @import("decode/window.zig").read(&reader, false);
    _ = win_info;
    const is_last = try reader.readBits(u1, 1);
    try std.testing.expectEqual(@as(u1, 1), is_last);
    const is_empty = try reader.readBits(u1, 1);
    try std.testing.expectEqual(@as(u1, 0), is_empty);
    const mnibbles = @as(usize, try reader.readBits(u2, 2)) + 4;
    const decoded_len = (try reader.readBits(usize, @intCast(mnibbles * 4))) + 1;
    try std.testing.expectEqual(plain.len, decoded_len);

    // Align remaining header bit stream into byte-0-aligned buffer as CopyDecoder does.
    const start_bit = reader.bitPosition();
    const rem_bits = wire.len * 8 - start_bit;
    const shifted = try allocator.alloc(u8, (rem_bits + 7) / 8 + 16);
    defer allocator.free(shifted);
    @memset(shifted, 0);
    for (0..rem_bits) |b| {
        const sb = start_bit + b;
        const bit_val = (wire[sb >> 3] >> @as(u3, @intCast(sb & 7))) & 1;
        shifted[b >> 3] |= @as(u8, bit_val) << @as(u3, @intCast(b & 7));
    }

    var trees: usize = 0;
    const normal_bits = try tbl.parseHeader(shifted, rem_bits, decoded_len, &trees);
    try std.testing.expect(!tbl.compact);
    try std.testing.expect(normal_bits > 0);
    try std.testing.expect(trees >= 3);

    // Verify normal burst decode produces exact prefix of `plain`.
    const hist = try allocator.alloc(u8, plain.len);
    defer allocator.free(hist);
    var in_read: usize = (normal_bits + 7) >> 3;
    var staged_cnt: u8 = @intCast(in_read * 8 - normal_bits);
    var staged: u128 = if (staged_cnt == 0) 0 else @as(u128, shifted[in_read - 1] >> @as(u3, @intCast(8 - staged_cnt)));
    var sbits: usize = normal_bits;
    var last_d = [4]usize{ 16, 15, 11, 4 };
    var prev = [2]u8{ 0, 0 };

    const normal_out = try tbl.stepBurst(
        shifted,
        &in_read,
        &staged,
        &staged_cnt,
        &sbits,
        hist,
        0,
        plain.len,
        0,
        plain.len,
        (1 << 22) - 16,
        &last_d,
        &prev,
        0,
        null,
        false,
        0,
        0,
        false,
    );
    try std.testing.expect(normal_out.emitted > 0);
    try std.testing.expectEqualSlices(u8, plain[0..normal_out.emitted], hist[0..normal_out.emitted]);

    // Now force compact (8, 6, 6) mode on the exact same header and verify identical decode!
    var c_trees: usize = 0;
    const compact_bits = try tbl.parseHeaderCompact(shifted, rem_bits, decoded_len, &c_trees);
    try std.testing.expect(tbl.compact);
    try std.testing.expectEqual(normal_bits, compact_bits);
    try std.testing.expectEqual(trees, c_trees);

    @memset(hist, 0);
    in_read = (compact_bits + 7) >> 3;
    staged_cnt = @intCast(in_read * 8 - compact_bits);
    staged = if (staged_cnt == 0) 0 else @as(u128, shifted[in_read - 1] >> @as(u3, @intCast(8 - staged_cnt)));
    sbits = compact_bits;
    last_d = .{ 16, 15, 11, 4 };
    prev = .{ 0, 0 };

    const compact_out = try tbl.stepBurst(
        shifted,
        &in_read,
        &staged,
        &staged_cnt,
        &sbits,
        hist,
        0,
        plain.len,
        0,
        plain.len,
        (1 << 22) - 16,
        &last_d,
        &prev,
        0,
        null,
        false,
        0,
        0,
        false,
    );
    try std.testing.expectEqual(normal_out.emitted, compact_out.emitted);
    try std.testing.expectEqualSlices(u8, plain[0..compact_out.emitted], hist[0..compact_out.emitted]);
}

pub fn testHostileAndBoundaryErrors(comptime B: type) !void {
    const plain = "Hostile truncation and concatenation boundary test payload! " ** 12;
    const wire = try B.encodePlannedStreamAlloc(allocator, plain);
    defer allocator.free(wire);

    // Truncated at every prefix length must return TruncatedFrame (or CorruptFrame) cleanly, never panic.
    const out = try allocator.alloc(u8, plain.len);
    defer allocator.free(out);
    for (0..wire.len) |cut| {
        const res = B.decodeStreamPrefixIntoWithOptions(wire[0..cut], out, .{});
        try std.testing.expectError(error.TruncatedFrame, res);
    }

    // Output buffer 1 byte too small must return OutputTooSmall.
    try std.testing.expectError(
        error.OutputTooSmall,
        B.decodeStreamPrefixIntoWithOptions(wire, out[0 .. plain.len - 1], .{}),
    );

    // Concatenated trailing garbage must be left unread (`input_read == wire.len`).
    const joined = try std.mem.concat(allocator, u8, &.{ wire, "TRAILING_BYTES_UNTOUCHED" });
    defer allocator.free(joined);
    const pfx = try B.decodeStreamPrefixIntoWithOptions(joined, out, .{});
    try std.testing.expectEqual(wire.len, pfx.input_read);
    try std.testing.expectEqual(plain.len, pfx.output_written);
    try std.testing.expectEqualSlices(u8, plain, out);
}
