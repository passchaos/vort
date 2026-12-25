const std = @import("std");
const zstd = @import("../../zstd.zig");
const testing = std.testing;
const Decoder = zstd.NativeIncrementalFrameDecoder;
const Pass = enum { prime, interrupt, reuse };

/// The libzstd 1.6.0 fixture uses explicit 1 KiB block delimiters and a 4 KiB
/// window. Blocks 4 and 5 need one byte before the physical local prefix.
/// Block 6 takes its entire 1 KiB match from the older span; its output ends
/// exactly where that span begins. Block 7 would overlap that span by one byte.
pub fn check(wire: []const u8, plain: []const u8) !void {
    const slots = try testing.allocator.alloc(Decoder, 2);
    defer testing.allocator.free(slots);
    var at: usize = 0;
    slots[at] = Decoder.initWithOptions(testing.allocator, .{ .max_window_size = 4096 });
    defer slots[at].deinit();

    for ([_]Pass{ .prime, .interrupt, .reuse }) |pass| {
        const d = &slots[at];
        if (pass != .prime) {
            d.reset();
            try testing.expectEqual(@as(u64, 0), d.snapshot().output_written);
            try testing.expect(d.direct_history.capacity >= 4096);
        }
        var read: usize = 0;
        var written: usize = 0;
        var saw_window = [_]bool{false} ** 10;
        var saw_refusal = false;
        var moved = false;
        var complete = false;
        var in_storage: [2][128]u8 = undefined;
        var out_storage: [3][64]u8 = undefined;
        for (0..2000) |i| {
            const decoder = &slots[at];
            const in_buf = &in_storage[i % in_storage.len];
            const out_buf = &out_storage[i % out_storage.len];
            @memset(in_buf, 0xd4);
            @memset(out_buf, 0x91);
            const start = 2 + i % 5;
            const in_len = @min(wire.len - read, @as(usize, 113));
            const input = in_buf[start..][0..in_len];
            const offered = ([_]usize{ 17, 31, 0, 43 })[i % 4];
            const output = out_buf[start..][0..offered];
            @memcpy(input, wire[read..][0..in_len]);
            const result = try decoder.step(input, output);
            const n = result.progress.output_written;
            try testing.expect(result.progress.input_read <= in_len and n <= offered);
            try testing.expect(n <= plain.len - written);
            try testing.expectEqualSlices(u8, wire[read..][0..in_len], input);
            try testing.expect(std.mem.allEqual(u8, in_buf[0..start], 0xd4));
            try testing.expect(std.mem.allEqual(u8, in_buf[start + in_len ..], 0xd4));
            try testing.expectEqualSlices(u8, plain[written..][0..n], output[0..n]);
            try testing.expect(std.mem.allEqual(u8, out_buf[0..start], 0x91));
            try testing.expect(std.mem.allEqual(u8, out_buf[start + n ..], 0x91));
            read += result.progress.input_read;
            written += n;
            @memset(in_buf, 0x2f);
            @memset(out_buf, 0x7b);
            const snapshot = decoder.snapshot();
            try testing.expectEqual(@as(u64, read), snapshot.input_received);
            try testing.expectEqual(@as(u64, written), snapshot.output_written);

            if (written % 1024 != 0) {
                const block = written / 1024;
                if (decoder.block_stream_stage == .owned_window) {
                    saw_window[block] = true;
                    if (pass == .interrupt and block == 5) break;
                    if (pass == .reuse and block == 6 and !moved) {
                        try testing.expectError(error.OutputTooSmall, decoder.finish());
                        const next = 1 - at;
                        slots[next] = decoder.*;
                        @memset(std.mem.asBytes(decoder), 0xa5);
                        at = next;
                        moved = true;
                    }
                } else if (block == 7 and decoder.block_stream_stage == .compressed_sequences) {
                    saw_refusal = true;
                }
            }
            if (read == wire.len and written == plain.len) {
                try slots[at].finish();
                complete = true;
                break;
            }
        }
        if (pass == .interrupt) {
            try testing.expect(saw_window[5] and !complete);
        } else {
            try testing.expect(complete);
            if (pass == .reuse) {
                try testing.expect(saw_window[4] and saw_window[5] and saw_window[6]);
                try testing.expect(!saw_window[7] and saw_refusal);
                try testing.expect(saw_window[8] and saw_window[9]);
                try testing.expect(moved);
            }
        }
    }
}
