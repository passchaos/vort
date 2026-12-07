//! Temporary audit: warmed Brotli allocation events and wire capture.
const std = @import("std");
const br = @import("br.zig");
const Counting = struct {
    backing: std.mem.Allocator,
    record: bool = false,
    events: usize = 0,
    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
    const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (self.record) self.events += 1;
        return self.backing.rawAlloc(len, alignment, ra);
    }
    fn resize(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (self.record) self.events += 1;
        return self.backing.rawResize(bytes, alignment, len, ra);
    }
    fn remap(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (self.record) self.events += 1;
        return self.backing.rawRemap(bytes, alignment, len, ra);
    }
    fn free(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(bytes, alignment, ra);
    }
};
fn fill(input: []u8, seed: u32) void {
    var state: u32 = seed;
    for (input, 0..) |*byte, i| {
        state = state *% 1_664_525 +% 1_013_904_223;
        byte.* = if (i >= 6000 and i % 5 == 0) input[i - 6000] else @truncate((state >> 24) % 180 + 20);
    }
}
pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    const first = try a.alloc(u8, 1 << 20);
    defer a.free(first);
    const second = try a.alloc(u8, 1 << 20);
    defer a.free(second);
    fill(first, 0x243f_6a88);
    fill(second, 0x9e37_79b9);
    for ([_]u4{ 5, 8, 11 }) |quality| {
        var counting = Counting{ .backing = a };
        var enc = br.PlannedStreamEncoder.init(counting.allocator());
        defer enc.deinit();
        const options = br.PlannedStreamChunksOptions{ .quality = quality };
        for ([_][]const u8{ first, first, second, second }) |input| _ = try enc.encodeChunksScratchWithOptions(&.{input}, options);
        counting.record = true;
        const reused = try enc.encodeChunksScratchWithOptions(&.{second}, options);
        counting.record = false;
        var header: [5]u8 = undefined;
        header[0] = quality;
        std.mem.writeInt(u32, header[1..5], @intCast(reused.len), .little);
        try stdout.writeAll(&header);
        try stdout.writeAll(reused);
        std.debug.print("brotli q{d}: warmed events={d} bytes={d}\n", .{ quality, counting.events, reused.len });
    }
    try stdout.flush();
}
