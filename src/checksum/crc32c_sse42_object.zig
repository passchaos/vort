//! Castagnoli CRC-32C fold with the SSE4.2 `crc32q`/`crc32l` instructions,
//! compiled into an object with `+sse4_2` and linked into binaries whose
//! baseline target lacks the feature. The entry takes plain integers and a
//! pointer so no vector type crosses the object boundary.
const std = @import("std");

const polynomial_reflected: u32 = 0x82f6_3b78;

export fn vort_crc32c_sse42_update(input: [*]const u8, len: usize) u32 {
    const bytes = input[0..len];
    var crc: u64 = 0xffff_ffff;
    var index: usize = 0;
    while (index + 8 <= len) : (index += 8) {
        const value = std.mem.readInt(u64, bytes[index..][0..8], .little);
        crc = crc32q(crc, value);
    }
    var acc: u32 = @truncate(crc);
    while (index + 4 <= len) : (index += 4) {
        const value = std.mem.readInt(u32, bytes[index..][0..4], .little);
        acc = crc32l(acc, value);
    }
    // Fewer than four tail bytes: a bitwise finish avoids carrying the
    // 256-entry table into this object for at most three bytes.
    while (index < len) : (index += 1) {
        acc ^= bytes[index];
        for (0..8) |_| {
            const mask: u32 = 0 -% (acc & 1);
            acc = (acc >> 1) ^ (polynomial_reflected & mask);
        }
    }
    return ~acc;
}

inline fn crc32q(acc_in: u64, value: u64) u64 {
    var acc = acc_in;
    asm volatile ("crc32q %[value], %[acc]"
        : [acc] "+r" (acc),
        : [value] "r" (value),
    );
    return acc;
}

inline fn crc32l(acc_in: u32, value: u32) u32 {
    var acc = acc_in;
    asm volatile ("crc32l %[value], %[acc]"
        : [acc] "+r" (acc),
        : [value] "r" (value),
    );
    return acc;
}
