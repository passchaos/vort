//! Adapt the existing wire writers to one fixed caller-owned slice.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Destination = struct {
    list: std.ArrayList(u8),
    refused_growth: bool = false,

    pub fn init(bytes: []u8) Destination {
        return .{ .list = .initBuffer(bytes) };
    }

    pub fn allocator(self: *Destination) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    pub fn mapError(self: *const Destination, err: anyerror) anyerror {
        return if (err == error.OutOfMemory and self.refused_growth) error.OutputTooSmall else err;
    }

    // ArrayList falls back to allocation after remap declines growth.
    // Record that refusal independently of the codec's scratch allocator.
    const vtable: Allocator.VTable = .{
        .alloc = refuseGrowth,
        .resize = Allocator.noResize,
        .remap = Allocator.noRemap,
        .free = Allocator.noFree,
    };

    fn refuseGrowth(context: *anyopaque, _: usize, _: std.mem.Alignment, _: usize) ?[*]u8 {
        const self: *Destination = @ptrCast(@alignCast(context));
        self.refused_growth = true;
        return null;
    }
};
