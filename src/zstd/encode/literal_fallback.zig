//! Exact bounded literal fallback planning, followed by winner-only emission.
const std = @import("std");

/// Codec supplies the established Huffman/FSE entropy and wire primitives.
/// A plan owns only fixed metadata; the input remains immutable until emission.
/// This producer is limited to one controlled block of at most 128 KiB.
pub fn Fallback(comptime Codec: type) type {
    return struct {
        pub const FseTree = struct {
            weights: [255]u8,
            weight_count: usize,
            metadata: Codec.FsePlan,
        };
        pub const Tree = union(enum) { reused, direct, fse: FseTree };
        pub const Huffman = struct {
            literal_plan: Codec.HuffmanPlan,
            tree: Tree,
            tree_bytes: usize,
            stream_bytes: [4]usize,
            stream_ends: [4]usize,
            stream_count: usize,
            header_bytes: usize,
            compressed_bytes: usize,
            payload_bytes: usize,
            wire_bytes: usize,
        };
        pub const Plan = union(enum) {
            raw: usize,
            huffman: Huffman,

            pub fn wireBytes(self: *const Plan) usize {
                return switch (self.*) {
                    .raw => |size| size,
                    .huffman => |value| value.wire_bytes,
                };
            }

            /// Raw/RLE leaves the previous tree intact. A successful Huffman
            /// winner publishes the fresh plan, including fresh frequencies.
            pub fn nextHuffman(self: *const Plan) ?Codec.HuffmanPlan {
                return switch (self.*) {
                    .raw => null,
                    .huffman => |value| value.literal_plan,
                };
            }
        };

        pub fn prepare(block: []const u8, previous: ?*const Codec.HuffmanPlan) Codec.Error!Plan {
            if (block.len > std.compress.zstd.block_size_max) return error.IntegerOverflow;
            const raw: Plan = .{ .raw = Codec.rawWireBytes(block) };
            const literal_plan = Codec.plan(block) orelse return raw;
            if (Codec.rejectRepeatedPattern(block)) return raw;
            var tree: Tree = .reused;
            var tree_bytes: usize = 0;
            if (previous == null or !Codec.sameTree(previous.?, &literal_plan)) {
                tree_bytes = if (literal_plan.max_symbol <= Codec.max_direct_symbol)
                    1 + (@as(usize, literal_plan.max_symbol) + 1) / 2
                else
                    std.math.maxInt(usize);
                tree = .direct;
                var weights: [255]u8 = undefined;
                const weight_count: usize = literal_plan.max_symbol;
                var counts: [16]u32 = @splat(0);
                var max_weight: u8 = 0;
                for (weights[0..weight_count], 0..) |*weight, symbol| {
                    weight.* = Codec.explicitWeight(&literal_plan, @intCast(symbol));
                    counts[weight.*] += 1;
                    max_weight = @max(max_weight, weight.*);
                }
                // The same strict log5/log6 and direct/FSE tie order as the
                // independent legacy emitter; no losing wire is built.
                for ([_]u8{ 5, 6 }) |table_log| {
                    const candidate = try Codec.prepareFse(weights[0..weight_count], &counts, max_weight, table_log) orelse continue;
                    const compressed = candidate.header_bytes + candidate.symbol_bytes;
                    if (compressed > 127 or 1 + compressed >= tree_bytes) continue;
                    tree = .{ .fse = .{ .weights = weights, .weight_count = weight_count, .metadata = candidate } };
                    tree_bytes = 1 + compressed;
                }
                if (tree_bytes == std.math.maxInt(usize)) return raw;
            }

            var stream_bytes: [4]usize = @splat(0);
            var stream_ends: [4]usize = @splat(0);
            const stream_count: usize = if (block.len <= 1023) 1 else 4;
            const segment_len = if (stream_count == 1) block.len else (block.len + 3) / 4;
            var start: usize = 0;
            var compressed_bytes = tree_bytes + @as(usize, if (stream_count == 4) 6 else 0);
            for (0..stream_count) |index| {
                const end = if (index + 1 == stream_count) block.len else segment_len * (index + 1);
                var bits: usize = 1; // Each reverse stream has its own end mark.
                if (stream_count == 1) {
                    for (literal_plan.frequencies, literal_plan.bit_counts) |frequency, width|
                        bits += @as(usize, frequency) * width;
                } else for (block[start..end]) |byte| bits += literal_plan.bit_counts[byte];
                stream_bytes[index] = (bits + 7) / 8;
                stream_ends[index] = end;
                if (index < 3 and stream_count == 4 and stream_bytes[index] > std.math.maxInt(u16)) return raw;
                compressed_bytes += stream_bytes[index];
                start = end;
            }
            const header_bytes = Codec.headerBytes(block.len, compressed_bytes) catch |err| switch (err) {
                error.UnsupportedZstdFeature => return raw,
                else => return err,
            };
            const payload_bytes = header_bytes + compressed_bytes + 1; // zero sequence count
            if (payload_bytes >= block.len) return raw;
            return .{ .huffman = .{
                .literal_plan = literal_plan,
                .tree = tree,
                .tree_bytes = tree_bytes,
                .stream_bytes = stream_bytes,
                .stream_ends = stream_ends,
                .stream_count = stream_count,
                .header_bytes = header_bytes,
                .compressed_bytes = compressed_bytes,
                .payload_bytes = payload_bytes,
                .wire_bytes = 3 + payload_bytes,
            } };
        }

        pub fn appendPrepared(allocator: std.mem.Allocator, out: *std.ArrayList(u8), block: []const u8, last: bool, plan: *const Plan) Codec.Error!void {
            const original = out.items.len;
            errdefer out.items.len = original;
            try out.ensureUnusedCapacity(allocator, plan.wireBytes());
            switch (plan.*) {
                .raw => try Codec.writeRaw(allocator, out, block, last),
                .huffman => |*value| {
                    if (value.stream_ends[value.stream_count - 1] != block.len) return error.CorruptFrame;
                    try Codec.writeBlockHeader(allocator, out, 2, value.payload_bytes, last);
                    try Codec.writeHeaderPrepared(allocator, out, block.len, value.compressed_bytes, value.header_bytes, std.meta.activeTag(value.tree) == .reused);
                    switch (value.tree) {
                        .reused => {},
                        .direct => try Codec.writeDirect(allocator, out, &value.literal_plan),
                        .fse => |*fse| {
                            out.appendAssumeCapacity(@intCast(fse.metadata.header_bytes + fse.metadata.symbol_bytes));
                            try Codec.writeFsePrepared(allocator, out, fse.weights[0..fse.weight_count], &fse.metadata);
                        },
                    }
                    if (value.stream_count == 4) {
                        var jump: [6]u8 = undefined;
                        inline for (0..3) |index| std.mem.writeInt(u16, jump[index * 2 ..][0..2], @intCast(value.stream_bytes[index]), .little);
                        out.appendSliceAssumeCapacity(&jump);
                    }
                    var start: usize = 0;
                    for (0..value.stream_count) |index| {
                        const end = value.stream_ends[index];
                        try writeStreamReserved(out, block[start..end], &value.literal_plan, value.stream_bytes[index]);
                        start = end;
                    }
                    out.appendAssumeCapacity(0);
                },
            }
            if (out.items.len - original != plan.wireBytes()) return error.CorruptFrame;
        }

        fn putByte(out: *std.ArrayList(u8), limit: usize, byte: u8) Codec.Error!void {
            if (out.items.len == limit) return error.CorruptFrame;
            out.appendAssumeCapacity(byte);
        }

        /// Emit exactly the saved stream length, with the established reverse
        /// canonical codes. No tree planning, length scan, or heap growth.
        pub fn writeStreamReserved(out: *std.ArrayList(u8), bytes: []const u8, plan: *const Codec.HuffmanPlan, size: usize) Codec.Error!void {
            if (size > out.capacity - out.items.len) return error.OutOfMemory;
            const limit = out.items.len + size;
            var accumulator: usize = 0;
            var bits: std.math.Log2Int(usize) = 0;
            var position = bytes.len;
            const lanes = if (@bitSizeOf(usize) >= 64) 4 else 2;
            comptime std.debug.assert(7 + lanes * 11 <= @bitSizeOf(usize));
            while (position >= lanes) {
                inline for (0..lanes) |lane| {
                    const symbol = bytes[position - lane - 1];
                    const width = plan.bit_counts[symbol];
                    if (width == 0 or width > 11) return error.CorruptFrame;
                    accumulator |= @as(usize, plan.codes[symbol]) << bits;
                    bits += @intCast(width);
                }
                while (bits >= 8) {
                    try putByte(out, limit, @truncate(accumulator));
                    accumulator >>= 8;
                    bits -= 8;
                }
                position -= lanes;
            }
            while (position != 0) {
                position -= 1;
                const symbol = bytes[position];
                const width = plan.bit_counts[symbol];
                if (width == 0 or width > 11) return error.CorruptFrame;
                accumulator |= @as(usize, plan.codes[symbol]) << bits;
                bits += @intCast(width);
                while (bits >= 8) {
                    try putByte(out, limit, @truncate(accumulator));
                    accumulator >>= 8;
                    bits -= 8;
                }
            }
            accumulator |= @as(usize, 1) << bits;
            bits += 1;
            try putByte(out, limit, @truncate(accumulator));
            if (out.items.len != limit) return error.CorruptFrame;
        }
    };
}
