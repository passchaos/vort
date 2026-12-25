const std = @import("std");
const zstd = @import("../../zstd.zig");
const testing = std.testing;
const Decoder = zstd.NativeIncrementalFrameDecoder;

const Run = enum { prime, interrupt, finish_reuse };

// The upstream frame has ten 1 KiB blocks in a 4 KiB window. Block 1 uses
// RLE literals and prior history, block 2 builds a Huffman table and later
// blocks reuse it. The checksum also covers bytes returned before each pause.
pub fn exercise(wire: []const u8, expected: []const u8) !void {
    var decoder = Decoder.initWithOptions(testing.allocator, .{ .max_window_size = 4096 });
    defer decoder.deinit();
    try session(&decoder, wire, expected, .prime);
    try testing.expect(decoder.direct_history.capacity >= 4096);
    decoder.reset();
    try session(&decoder, wire, expected, .interrupt);
    try testing.expect(decoder.block_stream_stage == .owned_window);
    try testing.expect(decoder.block_stream_decoded_block_remaining != 0);
    decoder.reset();
    const snapshot = decoder.snapshot();
    try testing.expectEqual(@as(u64, 0), snapshot.input_received);
    try testing.expectEqual(@as(u64, 0), snapshot.output_written);
    try session(&decoder, wire, expected, .finish_reuse);
}

fn session(decoder: *Decoder, wire: []const u8, expected: []const u8, run: Run) !void {
    const input_sizes = [_]usize{ 0, 3, 30, 67, 12, 151, 0, 55 };
    const output_sizes = [_]usize{ 0, 1, 0, 17, 65, 127, 31, 256 };
    var inputs: [2][168]u8 = undefined;
    var outputs: [3][272]u8 = undefined;
    var read: usize = 0;
    var written: usize = 0;
    var active_blocks = [_]bool{false} ** 10;
    const phase: usize = switch (run) {
        .prime => 0,
        .interrupt => 1,
        .finish_reuse => 2,
    };
    for (0..4000) |step| {
        const i = step + phase;
        const input = &inputs[i % inputs.len];
        const output = &outputs[i % outputs.len];
        @memset(input, 0xe3);
        @memset(output, 0x95);
        const src_start = 2 + i % 5;
        const dst_start = 3 + i % 7;
        const n = @min(wire.len - read, input_sizes[i % input_sizes.len]);
        const m = output_sizes[i % output_sizes.len];
        const src = input[src_start..][0..n];
        const dst = output[dst_start..][0..m];
        @memcpy(src, wire[read..][0..n]);

        const result = try decoder.step(src, dst);
        const consumed = result.progress.input_read;
        const made = result.progress.output_written;
        try testing.expect(consumed <= n and made <= m and made <= expected.len - written);
        try testing.expect(std.mem.allEqual(u8, input[0..src_start], 0xe3));
        try testing.expectEqualSlices(u8, wire[read..][0..n], src);
        try testing.expect(std.mem.allEqual(u8, input[src_start + n ..], 0xe3));
        try testing.expect(std.mem.allEqual(u8, output[0..dst_start], 0x95));
        try testing.expectEqualSlices(u8, expected[written..][0..made], dst[0..made]);
        try testing.expect(std.mem.allEqual(u8, output[dst_start + made ..], 0x95));
        @memset(input, 0x7c);
        @memset(output, 0x6a);

        read += consumed;
        written += made;
        const state = decoder.snapshot();
        try testing.expectEqual(@as(u64, read), state.input_received);
        try testing.expectEqual(@as(u64, written), state.output_written);
        if (decoder.block_stream_stage == .owned_window and written % 1024 != 0) {
            const block = written / 1024;
            try testing.expect(block < active_blocks.len);
            active_blocks[block] = true;
            if (block >= 5) {
                try testing.expectEqual(@as(usize, 4096), decoder.direct_history.items.len);
                try testing.expectEqual(written % 4096, decoder.direct_history_start);
                if (run == .interrupt) return;
            }
        }
        if (result.status == .done or (read == wire.len and written == expected.len)) {
            try decoder.finish();
            try testing.expectEqual(wire.len, read);
            try testing.expectEqual(expected.len, written);
            try testing.expect(run != .interrupt);
            if (run == .finish_reuse) {
                try testing.expect(active_blocks[1] and active_blocks[2] and active_blocks[5]);
            }
            return;
        }
        try testing.expect(n == 0 or m == 0 or consumed != 0 or made != 0);
    }
    return error.UnexpectedStall;
}
