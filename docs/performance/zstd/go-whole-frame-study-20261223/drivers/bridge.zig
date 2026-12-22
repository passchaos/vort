const std = @import("std");
const zstd = @import("codec");
const alloc = std.heap.c_allocator;
const Decoder = zstd.NativeFrameDecoder;

export fn frameCreate() ?*Decoder {
    const ctx = alloc.create(Decoder) catch return null;
    ctx.* = Decoder.init(alloc);
    return ctx;
}

export fn frameDecode(ctx: *Decoder, input: [*]const u8, size: usize, output: [*]u8, capacity: usize) usize {
    return ctx.decodeIntoSlice(input[0..size], output[0..capacity]) catch std.math.maxInt(usize);
}

export fn frameFree(ctx: *Decoder) void {
    ctx.deinit();
    alloc.destroy(ctx);
}
