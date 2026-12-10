//! History allocation for retrying a summary after a context needs discarded bytes.
const std = @import("std");

pub const Replay = struct {
    /// Available heap for optional growth, excluding other live allocations.
    spare_limit: usize,
    previous: usize = 0,

    pub fn allocate(self: *Replay, allocator: std.mem.Allocator, required: usize, maximum: usize) error{ OutOfMemory, UnsupportedBrotliFeature }![]u8 {
        // Each exhausted pass must identify a farther legal copy. A full
        // window covers all legal backward copies, including Large Window.
        if (required <= self.previous or required > maximum) return error.UnsupportedBrotliFeature;
        // Start at the observed distance. Geometric growth on later misses
        // avoids replaying the stream once for each slightly farther copy.
        const grown = @min(self.previous *| 2, maximum, self.spare_limit);
        var target = @max(required, grown);
        while (true) {
            const bytes = allocator.alloc(u8, target) catch |err| {
                if (target == required) return err;
                // A backing allocator can have a tighter limit than the codec.
                // Reduce optional capacity and remember the failed upper bound
                // so subsequent passes converge on the space it can supply.
                self.spare_limit = target - 1;
                target = required + (target - required) / 2;
                continue;
            };
            self.previous = bytes.len;
            return bytes;
        }
    }
};

test "Brotli decode total memory replay fits an independently bounded allocator" {
    var bytes: [80]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&bytes);
    const allocator = fixed.allocator();
    var replay = Replay{ .spare_limit = 128 };
    const first = try replay.allocate(allocator, 60, 128);
    try std.testing.expectEqual(@as(usize, 60), first.len);
    allocator.free(first);
    const larger = try replay.allocate(allocator, 65, 128);
    try std.testing.expect(larger.len >= 65 and larger.len <= bytes.len);
    allocator.free(larger);
    try std.testing.expectError(error.OutOfMemory, replay.allocate(allocator, bytes.len + 1, 128));
}
