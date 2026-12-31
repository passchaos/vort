const std = @import("std");
const builtin = @import("builtin");

const short_copy_width = 16;

const use_x86_64_rep_ops = builtin.cpu.arch == .x86_64 and builtin.zig_backend == .stage2_llvm;

/// Fast non-overlapping byte fill without calling `compiler_rt.memset` or
/// triggering LLVM `LoopIdiomRecognize` degradation on medium lengths.
pub inline fn fillByte(dest: []u8, value: u8) void {
    const len = dest.len;
    if (len == 0) return;
    if (comptime use_x86_64_rep_ops) {
        if (len >= 64) {
            var ptr = dest.ptr;
            var count = len;
            asm volatile ("rep stosb"
                : [ptr] "+{rdi}" (ptr),
                  [count] "+{rcx}" (count),
                : [val] "{al}" (value),
                : .{ .memory = true });
            return;
        }
    }
    if (len >= 32) {
        const vec: @Vector(32, u8) = @splat(value);
        var i: usize = 0;
        while (i + 32 <= len) : (i += 32) dest[i..][0..32].* = vec;
        dest[len - 32 ..][0..32].* = vec;
        return;
    }
    if (len >= 16) {
        const vec: @Vector(16, u8) = @splat(value);
        dest[0..16].* = vec;
        dest[len - 16 ..][0..16].* = vec;
        return;
    }
    if (len >= 8) {
        const w = @as(u64, value) *% 0x0101_0101_0101_0101;
        std.mem.writeInt(u64, dest[0..8], w, .little);
        std.mem.writeInt(u64, dest[len - 8 ..][0..8], w, .little);
        return;
    }
    if (len >= 4) {
        const w = @as(u32, value) *% 0x0101_0101;
        std.mem.writeInt(u32, dest[0..4], w, .little);
        std.mem.writeInt(u32, dest[len - 4 ..][0..4], w, .little);
        return;
    }
    if (len >= 2) {
        dest[0] = value;
        dest[1] = value;
        dest[len - 1] = value;
        return;
    }
    dest[0] = value;
}

/// Fast non-overlapping byte copy: inline overlapping vector/scalar moves
/// for `< 128`, 4x32B SIMD loop for `128..16383`, and ERMSB `rep movsb`
/// for `>= 16384`. Avoids `compiler_rt.memcpy.memcpyFast` call overhead.
pub inline fn copyBytesFast(dest: []u8, src: []const u8) void {
    std.debug.assert(dest.len == src.len);
    const len = dest.len;
    if (comptime use_x86_64_rep_ops) {
        if (len >= 16384) {
            var d = dest.ptr;
            var s = src.ptr;
            var count = len;
            asm volatile ("rep movsb"
                : [d] "+{rdi}" (d),
                  [s] "+{rsi}" (s),
                  [count] "+{rcx}" (count),
                :
                : .{ .memory = true });
            return;
        }
    }
    if (len >= 128) {
        var i: usize = 0;
        while (i + 128 <= len) : (i += 128) {
            const v0: @Vector(32, u8) = src[i..][0..32].*;
            const v1: @Vector(32, u8) = src[i + 32 ..][0..32].*;
            const v2: @Vector(32, u8) = src[i + 64 ..][0..32].*;
            const v3: @Vector(32, u8) = src[i + 96 ..][0..32].*;
            dest[i..][0..32].* = v0;
            dest[i + 32 ..][0..32].* = v1;
            dest[i + 64 ..][0..32].* = v2;
            dest[i + 96 ..][0..32].* = v3;
        }
        while (i + 32 <= len) : (i += 32) {
            const v: @Vector(32, u8) = src[i..][0..32].*;
            dest[i..][0..32].* = v;
        }
        const tail: @Vector(32, u8) = src[len - 32 ..][0..32].*;
        dest[len - 32 ..][0..32].* = tail;
        return;
    }
    if (len >= 32) {
        if (len >= 64) {
            const v0: @Vector(32, u8) = src[0..32].*;
            const v1: @Vector(32, u8) = src[32..64].*;
            const v2: @Vector(32, u8) = src[len - 64 ..][0..32].*;
            const v3: @Vector(32, u8) = src[len - 32 ..][0..32].*;
            dest[0..32].* = v0;
            dest[32..64].* = v1;
            dest[len - 64 ..][0..32].* = v2;
            dest[len - 32 ..][0..32].* = v3;
        } else {
            const v0: @Vector(32, u8) = src[0..32].*;
            const v1: @Vector(32, u8) = src[len - 32 ..][0..32].*;
            dest[0..32].* = v0;
            dest[len - 32 ..][0..32].* = v1;
        }
        return;
    }
    if (len >= 16) {
        const v0: @Vector(16, u8) = src[0..16].*;
        const v1: @Vector(16, u8) = src[len - 16 ..][0..16].*;
        dest[0..16].* = v0;
        dest[len - 16 ..][0..16].* = v1;
        return;
    }
    if (len >= 8) {
        const v0 = src[0..8].*;
        const v1 = src[len - 8 ..][0..8].*;
        dest[0..8].* = v0;
        dest[len - 8 ..][0..8].* = v1;
        return;
    }
    if (len >= 4) {
        const v0 = src[0..4].*;
        const v1 = src[len - 4 ..][0..4].*;
        dest[0..4].* = v0;
        dest[len - 4 ..][0..4].* = v1;
        return;
    }
    if (len >= 2) {
        const v0 = src[0..2].*;
        const v1 = src[len - 2 ..][0..2].*;
        dest[0..2].* = v0;
        dest[len - 2 ..][0..2].* = v1;
        return;
    }
    if (len == 1) dest[0] = src[0];
}

/// Fast in-window Brotli match copy. Never writes past `writable_end`.
pub inline fn appendFast(output: []u8, written: *usize, distance: usize, len: usize, writable_end: usize) void {
    std.debug.assert(len != 0);
    const destination = written.*;
    const source = destination - distance;
    std.debug.assert(writable_end <= output.len);
    std.debug.assert(len <= writable_end - destination);
    written.* = destination + len;
    const available = writable_end - destination;

    if (distance >= 16) {
        if (len <= 16 and available >= 16) {
            const v0: @Vector(16, u8) = output[source..][0..16].*;
            output[destination..][0..16].* = v0;
            return;
        }
        if (len <= 32 and available >= 32) {
            const v0: @Vector(16, u8) = output[source..][0..16].*;
            output[destination..][0..16].* = v0;
            const v1: @Vector(16, u8) = output[source + 16 ..][0..16].*;
            output[destination + 16 ..][0..16].* = v1;
            return;
        }
        if (len <= distance) {
            copyBytesFast(output[destination..][0..len], output[source..][0..len]);
            return;
        }
    } else if (distance >= 8 and len <= 16 and available >= 16) {
        const w0 = output[source..][0..8].*;
        output[destination..][0..8].* = w0;
        const w1 = output[source + 8 ..][0..8].*;
        output[destination + 8 ..][0..8].* = w1;
        return;
    } else if (len <= distance) {
        copyBytesFast(output[destination..][0..len], output[source..][0..len]);
        return;
    }
    appendOverlapCold(output, destination, source, distance, len);
}

noinline fn appendOverlapCold(output: []u8, destination: usize, source: usize, distance: usize, len: usize) void {
    if (distance == 1) {
        fillByte(output[destination..][0..len], output[source]);
        return;
    }
    copyBytesFast(output[destination..][0..distance], output[source..][0..distance]);
    var copied = distance;
    while (copied < len) {
        const n = @min(copied, len - copied);
        copyBytesFast(output[destination + copied ..][0..n], output[destination..][0..n]);
        copied += n;
    }
}

/// Replay an in-window Brotli copy into caller-owned output.
///
/// One source period is copied first, then the initialized prefix doubles. This
/// preserves overlapping LZ77 semantics while avoiding one branch and bounds
/// calculation per output byte. `writable_end` bounds bytes that the current
/// meta-block will initialize before returning successfully, allowing short,
/// non-overlapping copies to use the same fixed-width first move as libbrotli
/// without touching bytes outside the meta-block.
pub fn append(output: []u8, written: *usize, distance: usize, len: usize, writable_end: usize) void {
    const destination = written.*;
    const source = destination - distance;
    std.debug.assert(writable_end <= output.len);
    std.debug.assert(len <= writable_end - destination);
    written.* += len;
    if (len != 0 and len <= 32 and distance >= short_copy_width) {
        const available = writable_end - destination;
        if (available >= 32) {
            // Keep these moves ordered: at distances 16--31, the first move
            // initializes the bytes that the second move may read.
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            if (len > 16)
                @memcpy(output[destination + 16 ..][0..16], output[source + 16 ..][0..16]);
            return;
        }
        if (len <= 16 and available >= 16) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            return;
        }
    }
    if (len <= distance) {
        @memcpy(output[destination..][0..len], output[source..][0..len]);
        return;
    }
    @memcpy(output[destination..][0..distance], output[source..][0..distance]);
    var copied = distance;
    while (copied < len) {
        const n = @min(copied, len - copied);
        @memcpy(output[destination + copied ..][0..n], output[destination..][0..n]);
        copied += n;
    }
}

/// Match-copy entry point for decoded Brotli commands, whose copy length is
/// guaranteed non-zero by the command alphabet. This intentionally duplicates
/// the compact policy above so callers that need zero-length behavior retain
/// their established generated code.
pub fn appendNonZero(output: []u8, written: *usize, distance: usize, len: usize, writable_end: usize) void {
    std.debug.assert(len != 0);
    const destination = written.*;
    const source = destination - distance;
    std.debug.assert(writable_end <= output.len);
    std.debug.assert(len <= writable_end - destination);
    written.* += len;
    if (len <= 32 and distance >= short_copy_width) {
        const available = writable_end - destination;
        if (available >= 32) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            if (len > 16)
                @memcpy(output[destination + 16 ..][0..16], output[source + 16 ..][0..16]);
            return;
        }
        if (len <= 16 and available >= 16) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            return;
        }
    }
    if (len <= distance) {
        @branchHint(.likely);
        @memcpy(output[destination..][0..len], output[source..][0..len]);
        return;
    }
    @memcpy(output[destination..][0..distance], output[source..][0..distance]);
    var copied = distance;
    while (copied < len) {
        const n = @min(copied, len - copied);
        @memcpy(output[destination + copied ..][0..n], output[destination..][0..n]);
        copied += n;
    }
}

/// Match-copy policy for the full literal-tree decoder. That executor's
/// measured workloads benefit from keeping the next copy tier in fixed,
/// ordered 16-byte moves; narrower decoders retain `append`'s smaller branch
/// footprint.
pub fn appendWide(output: []u8, written: *usize, distance: usize, len: usize, writable_end: usize) void {
    if (len == 0) return;
    appendWideNonZero(output, written, distance, len, writable_end);
}

/// Full-tier copy entry point for decoded Brotli commands, whose copy length
/// is guaranteed non-zero by the command alphabet.
pub fn appendWideNonZero(output: []u8, written: *usize, distance: usize, len: usize, writable_end: usize) void {
    if (comptime builtin.cpu.arch != .x86_64)
        return append(output, written, distance, len, writable_end);

    std.debug.assert(len != 0);
    const destination = written.*;
    const source = destination - distance;
    std.debug.assert(writable_end <= output.len);
    std.debug.assert(len <= writable_end - destination);
    written.* += len;
    if (distance >= short_copy_width) {
        const available = writable_end - destination;
        if (len <= 32 and available >= 32) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            if (len > 16)
                @memcpy(output[destination + 16 ..][0..16], output[source + 16 ..][0..16]);
            return;
        }
        if (len <= 64 and available >= 64) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            @memcpy(output[destination + 16 ..][0..16], output[source + 16 ..][0..16]);
            @memcpy(output[destination + 32 ..][0..16], output[source + 32 ..][0..16]);
            if (len > 48)
                @memcpy(output[destination + 48 ..][0..16], output[source + 48 ..][0..16]);
            return;
        }
        if (len <= 16 and available >= 16) {
            @memcpy(output[destination..][0..16], output[source..][0..16]);
            return;
        }
    }
    if (len <= distance) {
        @memcpy(output[destination..][0..len], output[source..][0..len]);
        return;
    }
    @memcpy(output[destination..][0..distance], output[source..][0..distance]);
    var copied = distance;
    while (copied < len) {
        const n = @min(copied, len - copied);
        @memcpy(output[destination + copied ..][0..n], output[destination..][0..n]);
        copied += n;
    }
}

test "Brotli match copy preserves overlapping period" {
    var output: [64]u8 = undefined;
    @memcpy(output[0..5], "abcde");
    var written: usize = 5;
    append(&output, &written, 5, 37, output.len);
    for (output[0..written], 0..) |byte, index| {
        try std.testing.expectEqual("abcde"[index % 5], byte);
    }
}

test "Brotli match copy handles non-overlap" {
    var output: [16]u8 = undefined;
    @memcpy(output[0..8], "abcdefgh");
    var written: usize = 8;
    append(&output, &written, 8, 4, 12);
    try std.testing.expectEqualSlices(u8, "abcdefghabcd", output[0..written]);
}

test "Brotli match copy bounds speculative short copy to the meta-block" {
    var output: [48]u8 = @splat(0xcc);
    @memcpy(output[0..16], "abcdefghijklmnop");
    var written: usize = 16;
    append(&output, &written, 16, 3, 32);

    try std.testing.expectEqual(@as(usize, 19), written);
    try std.testing.expectEqualSlices(u8, "abc", output[16..written]);
    try std.testing.expectEqualSlices(u8, "defghijklmnop", output[written..32]);
    try std.testing.expectEqualSlices(u8, &(@as([16]u8, @splat(0xcc))), output[32..]);
}

test "Brotli match copy matches scalar replay across short widths and boundaries" {
    const start = 128;
    for (1..65) |distance| {
        for (0..65) |len| {
            for ([_]usize{ 0, 1, 15, 16, 31, 32 }) |slack| {
                var actual: [256]u8 = @splat(0xc7);
                for (actual[0..start], 0..) |*byte, index| byte.* = @truncate(index * 37 + 11);
                const before = actual;
                var expected = actual;
                for (0..len) |index| expected[start + index] = expected[start + index - distance];
                const end = start + len + slack;
                var written: usize = start;
                append(&actual, &written, distance, len, end);
                try std.testing.expectEqual(start + len, written);
                try std.testing.expectEqualSlices(u8, expected[0..written], actual[0..written]);
                try std.testing.expectEqualSlices(u8, before[end..], actual[end..]);
                if (len == 0) try std.testing.expectEqualSlices(u8, &before, &actual);

                if (len != 0) {
                    var nonzero = before;
                    var nonzero_written: usize = start;
                    appendNonZero(&nonzero, &nonzero_written, distance, len, end);
                    try std.testing.expectEqual(written, nonzero_written);
                    try std.testing.expectEqualSlices(u8, actual[0..written], nonzero[0..nonzero_written]);
                    try std.testing.expectEqualSlices(u8, before[end..], nonzero[end..]);
                }
            }
        }
    }
}

test "Brotli wide match copy matches scalar replay across fixed tiers" {
    const start = 128;
    for (1..65) |distance| {
        for (0..65) |len| {
            for ([_]usize{ 0, 1, 15, 16, 31, 32, 47, 48, 63, 64 }) |slack| {
                var actual: [320]u8 = @splat(0xc7);
                for (actual[0..start], 0..) |*byte, index| byte.* = @truncate(index * 37 + 11);
                const before = actual;
                var expected = actual;
                for (0..len) |index| expected[start + index] = expected[start + index - distance];
                const end = start + len + slack;
                var written: usize = start;
                if (len == 0)
                    appendWide(&actual, &written, distance, len, end)
                else
                    appendWideNonZero(&actual, &written, distance, len, end);
                try std.testing.expectEqual(start + len, written);
                try std.testing.expectEqualSlices(u8, expected[0..written], actual[0..written]);
                try std.testing.expectEqualSlices(u8, before[end..], actual[end..]);
                if (len == 0) try std.testing.expectEqualSlices(u8, &before, &actual);
            }
        }
    }
}
