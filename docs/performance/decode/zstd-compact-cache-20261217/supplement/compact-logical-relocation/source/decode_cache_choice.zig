const small = @import("decode_cache.zig");
const compact = @import("compact_decode_cache.zig");

pub const Kind = enum { small, compact, ordinary };
pub const compact_content_size_max: u64 = 1024 * 1024;

pub fn frameKind(content_size: ?u64) Kind {
    const size = content_size orelse return .small;
    if (size <= 512 * 1024) return .small;
    return if (size <= compact_content_size_max) .compact else .ordinary;
}

pub fn Choice(comptime Spec: type, comptime copySpec: anytype) type {
    return union(enum) {
        const Self = @This();
        small: small.Cache(Spec),
        compact: compact.Cache(Spec),

        pub fn hitCount(self: *const Self) usize {
            return switch (self.*) {
                inline else => |*cache| cache.hit_count,
            };
        }

        /// Called only at a frame boundary; no borrowed table can survive it.
        pub fn select(self: *Self, kind: Kind) void {
            if (kind == .ordinary) return;
            const same = switch (self.*) {
                .small => kind == .small,
                .compact => kind == .compact,
            };
            if (same) return;
            const hits = self.hitCount();
            self.* = switch (kind) {
                .small => .{ .small = .{ .hit_count = hits } },
                .compact => .{ .compact = .{ .hit_count = hits } },
                .ordinary => unreachable,
            };
        }

        pub fn findInto(self: *Self, out: *Spec, block: []const u8, description_start: usize, sequence_count: usize) ?usize {
            return switch (self.*) {
                .small => |*cache| blk: {
                    const hit = cache.find(block, description_start, sequence_count) orelse break :blk null;
                    copySpec(out, hit.spec, description_start + hit.description_len);
                    break :blk hit.description_len;
                },
                .compact => |*cache| cache.findInto(out, block, description_start, sequence_count),
            };
        }

        // The established mixed-mode terminal paths borrow only the old small
        // cache. Compact entries never expose a pool view.
        pub fn find(self: *Self, block: []const u8, description_start: usize, sequence_count: usize) ?small.Cache(Spec).Hit {
            return switch (self.*) {
                .small => |*cache| cache.find(block, description_start, sequence_count),
                .compact => null,
            };
        }

        pub fn store(self: *Self, block: []const u8, description_start: usize, sequence_count: usize, spec: *const Spec) void {
            switch (self.*) {
                .small => |*cache| cache.store(block, description_start, sequence_count, spec.*),
                .compact => |*cache| cache.store(block, description_start, sequence_count, spec),
            }
        }
    };
}
