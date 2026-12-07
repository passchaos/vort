//! Independent requested-byte accounting and public stream drivers. No RSS,
//! allocator metadata, caller fixture/output storage or timing is measured.
const std = @import("std");
pub const core = @import("../../../core.zig");
pub const shared = @import("../../../io/requested_heap_budget.zig");
pub const a = std.testing.allocator;
pub const Kind = enum { raw, zlib, gzip };
pub const source_text = @embedFile("../encoder/resource_budget.zig");
pub const payload = source_text[0..@min(source_text.len, 3072)];
pub const suffix = "second stream exercises retained capacities and a different dictionary\n" ** 3;
pub const dictionary = "resource budget dictionary retained capacities and stream accounting\n";
pub const next_dictionary = "second stream exercises retained capacities and a different dictionary\n";

pub const Tracker = struct {
    backing: std.mem.Allocator = a,
    live: usize = 0,
    peak: usize = 0,
    allocated: usize = 0,
    freed: usize = 0,
    allocations: usize = 0,
    active: usize = 0,
    moving_refusals: usize = 0,
    const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
    pub fn allocator(self: *Tracker) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
    pub fn beginMeasurement(self: *Tracker) void {
        self.peak = self.live;
    }
    fn change(self: *Tracker, old: usize, new: usize) void {
        std.debug.assert(self.live >= old);
        if (new >= old) self.allocated += new - old else self.freed += old - new;
        self.live = self.live - old + new;
        self.peak = @max(self.peak, self.live);
    }
    fn alloc(raw: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Tracker = @ptrCast(@alignCast(raw));
        const memory = self.backing.rawAlloc(len, alignment, ra) orelse return null;
        // Make every unused capacity byte observable without depending on
        // uninitialized allocator contents. Production cannot rely on these.
        @memset(memory[0..len], 0xa5);
        self.allocations += 1;
        self.active += 1;
        self.change(0, len);
        return memory;
    }
    fn resize(raw: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
        const self: *Tracker = @ptrCast(@alignCast(raw));
        if (len > memory.len) {
            self.moving_refusals += 1;
            return false;
        }
        if (!self.backing.rawResize(memory, alignment, len, ra)) return false;
        self.change(memory.len, len);
        return true;
    }
    fn remap(raw: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) ?[*]u8 {
        const self: *Tracker = @ptrCast(@alignCast(raw));
        if (len > memory.len) {
            self.moving_refusals += 1;
            return null;
        }
        const memory_new = self.backing.rawRemap(memory, alignment, len, ra) orelse return null;
        self.change(memory.len, len);
        return memory_new;
    }
    fn free(raw: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Tracker = @ptrCast(@alignCast(raw));
        self.backing.rawFree(memory, alignment, ra);
        std.debug.assert(self.active != 0);
        self.active -= 1;
        self.change(memory.len, 0);
    }
    pub fn balanced(self: *const Tracker) !void {
        try std.testing.expectEqual(@as(usize, 0), self.live);
        try std.testing.expectEqual(@as(usize, 0), self.active);
        try std.testing.expectEqual(self.allocated, self.freed);
    }
};

pub fn rawOf(encoder: anytype) if (@hasField(@TypeOf(encoder.*), "raw")) @TypeOf(&encoder.raw) else @TypeOf(encoder) {
    return if (@hasField(@TypeOf(encoder.*), "raw")) &encoder.raw else encoder;
}
pub fn setOptionsPolicy(encoder_options: anytype, cap: ?usize, profile: ?*shared.EncodeMemoryProfile) void {
    const target = if (@hasField(@TypeOf(encoder_options.*), "raw")) &encoder_options.raw.compression else &encoder_options.compression;
    target.max_total_working_memory = cap;
    target.memory_profile = profile;
}
pub fn setPolicy(encoder: anytype, cap: ?usize, profile: ?*shared.EncodeMemoryProfile) void {
    setOptionsPolicy(&encoder.options, cap, profile);
    if (@hasField(@TypeOf(encoder.*), "raw")) setOptionsPolicy(&encoder.raw.options, cap, profile);
}
pub fn options(comptime C: type, comptime E: type, cap: ?usize, profile: ?*shared.EncodeMemoryProfile) !E.Options {
    var value: E.Options = .{};
    const raw = if (@hasField(E.Options, "raw")) &value.raw else &value;
    raw.block_len = 97;
    raw.compression = try C.optionsForZlibLevel(1);
    if (@hasField(E.Options, "header")) value.header = .{ .extra = "budget-extra", .filename = "budget.bin", .comment = "resource contract", .header_crc = true };
    setOptionsPolicy(&value, cap, profile);
    return value;
}
pub fn init(comptime C: type, comptime E: type, comptime kind: Kind, allocator: std.mem.Allocator, cap: ?usize, profile: ?*shared.EncodeMemoryProfile) !E {
    const value = try options(C, E, cap, profile);
    return if (kind == .gzip) E.initWithOptions(allocator, value) else E.initWithDictionary(allocator, value, dictionary);
}
pub fn capacityBytes(list: anytype) []u8 {
    return std.mem.sliceAsBytes(list.allocatedSlice());
}
pub const Spans = struct {
    values: [9][]u8 = undefined,
    len: usize = 0,
    fn add(self: *Spans, list: anytype) void {
        self.values[self.len] = capacityBytes(list);
        self.len += 1;
    }
    pub fn collect(encoder: anytype) Spans {
        const raw = rawOf(encoder);
        var spans: Spans = .{};
        spans.add(raw.state.bytes);
        inline for (.{ "plan_tokens", "plain", "history", "pending" }) |field| spans.add(@field(raw, field));
        inline for (.{ "head", "head_epoch", "prev" }) |field| spans.add(@field(raw.match_finder, field));
        if (@hasField(@TypeOf(encoder.*), "raw")) spans.add(encoder.pending);
        return spans;
    }
    pub fn bytes(self: Spans) usize {
        var result: usize = 0;
        for (self.values[0..self.len]) |span| result += span.len;
        return result;
    }
};
fn seed(list: anytype, allocator: std.mem.Allocator) !void {
    const Item = @typeInfo(@TypeOf(list.items)).pointer.child;
    try list.ensureTotalCapacityPrecise(allocator, @max(@as(usize, 16), 512 / @sizeOf(Item)));
}
/// Call only before first budget binding; every seeded allocation is existing
/// caller-owned capacity which the first public operation must adopt once.
pub fn seedAll(encoder: anytype) !void {
    const raw = rawOf(encoder);
    try seed(&raw.state.bytes, raw.allocator);
    inline for (.{ "plan_tokens", "plain", "history", "pending" }) |field| try seed(&@field(raw, field), raw.allocator);
    inline for (.{ "head", "head_epoch", "prev" }) |field| try seed(&@field(raw.match_finder, field), raw.allocator);
    if (@hasField(@TypeOf(encoder.*), "raw")) try seed(&encoder.pending, encoder.allocator);
}
pub fn measure(encoder: anytype, tracker: *const Tracker, profile: ?*shared.EncodeMemoryProfile, compare_peak: bool) !void {
    const memory = encoder.memorySnapshot();
    const retained = Spans.collect(encoder).bytes();
    if (memory.available) {
        try std.testing.expectEqual(shared.control_bytes, memory.control_bytes);
        try std.testing.expectEqual(retained + shared.control_bytes, memory.live_requested_bytes);
        try std.testing.expectEqual(tracker.live, memory.live_requested_bytes);
        if (compare_peak) try std.testing.expectEqual(tracker.peak, memory.peak_requested_bytes);
        if (profile) |p| {
            try std.testing.expect(p.available);
            try std.testing.expectEqual(memory.live_requested_bytes, p.live_requested_bytes);
            try std.testing.expectEqual(memory.limit, p.limit);
            if (compare_peak) try std.testing.expectEqual(memory.peak_requested_bytes, p.peak_requested_bytes);
        }
    } else {
        try std.testing.expect(profile == null);
        try std.testing.expectEqualDeep(shared.Snapshot{}, memory);
        try std.testing.expectEqual(retained, tracker.live);
    }
}
pub fn progress(encoder: anytype, before: anytype, actual: core.Progress, input_len: usize, output_len: usize) !void {
    try std.testing.expect(actual.input_read <= input_len and actual.output_written <= output_len);
    const after = encoder.snapshot();
    try std.testing.expectEqual(@as(core.StreamCount, @intCast(actual.input_read)), after.input_read - before.input_read);
    try std.testing.expectEqual(@as(core.StreamCount, @intCast(actual.output_written)), after.output_written - before.output_written);
}
pub fn step(encoder: anytype, input: []const u8, output: []u8, tracker: ?*const Tracker, profile: ?*shared.EncodeMemoryProfile) !core.StepResult {
    const before = encoder.snapshot();
    if (profile == null and !encoder.memorySnapshot().available) {
        const legacy = try encoder.step(input, output);
        try progress(encoder, before, legacy.progress, input.len, output.len);
        if (tracker) |t| try measure(encoder, t, null, true);
        return legacy;
    }
    const outcome = encoder.stepDetailed(input, output);
    const result = switch (outcome) {
        .result => |value| value,
        .failure => |failed| {
            try progress(encoder, before, failed.progress, input.len, output.len);
            return failed.err;
        },
    };
    try progress(encoder, before, result.progress, input.len, output.len);
    if (tracker) |t| try measure(encoder, t, profile, true);
    return result;
}
pub fn feed(encoder: anytype, input: []const u8, wire: *std.ArrayList(u8), input_quantum: usize, output_quantum: usize, tracker: ?*const Tracker, profile: ?*shared.EncodeMemoryProfile) !void {
    var output: [256]u8 = undefined;
    var offset: usize = 0;
    for (0..input.len * 16 + 4096) |_| {
        if (offset == input.len) return;
        const offered = input[offset..@min(input.len, offset + input_quantum)];
        const result = try step(encoder, offered, output[0..output_quantum], tracker, profile);
        offset += result.progress.input_read;
        try wire.appendSlice(a, output[0..result.progress.output_written]);
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    return error.TestUnexpectedResult;
}
pub fn drain(encoder: anytype, wire: *std.ArrayList(u8), output_quantum: usize, finished: bool, tracker: ?*const Tracker, profile: ?*shared.EncodeMemoryProfile) !void {
    var output: [256]u8 = undefined;
    for (0..65536) |_| {
        const result = try step(encoder, "", output[0..output_quantum], tracker, profile);
        try wire.appendSlice(a, output[0..result.progress.output_written]);
        if (finished and result.status == .done) return;
        if (!finished and result.status == .need_input) return;
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    return error.TestUnexpectedResult;
}
pub fn finish(encoder: anytype, wire: *std.ArrayList(u8), output_quantum: usize, tracker: ?*const Tracker, profile: ?*shared.EncodeMemoryProfile) !void {
    encoder.finish();
    try drain(encoder, wire, output_quantum, true, tracker, profile);
}
pub fn decoded(comptime C: type, comptime kind: Kind, wire: []const u8, plain: []const u8, dict: []const u8) !void {
    const result = switch (kind) {
        .raw => try C.decodeRawAutoAllocWithDictionary(a, wire, dict),
        .zlib => try C.decodeZlibAllocWithDictionary(a, wire, dict),
        .gzip => try C.decodeGzipAlloc(a, wire),
    };
    defer a.free(result);
    try std.testing.expectEqualSlices(u8, plain, result);
}
pub const Saved = struct {
    receiver: []u8,
    spans: Spans,
    copies: [9][]u8 = undefined,
    copied: usize = 0,
    pub fn init(encoder: anytype) !Saved {
        var self: Saved = .{ .receiver = try a.dupe(u8, std.mem.asBytes(encoder)), .spans = Spans.collect(encoder) };
        errdefer self.deinit();
        for (self.spans.values[0..self.spans.len]) |span| {
            self.copies[self.copied] = try a.dupe(u8, span);
            self.copied += 1;
        }
        return self;
    }
    pub fn deinit(self: *Saved) void {
        a.free(self.receiver);
        for (self.copies[0..self.copied]) |copy| a.free(copy);
    }
    pub fn unchanged(self: *const Saved, encoder: anytype) !void {
        try std.testing.expectEqualSlices(u8, self.receiver, std.mem.asBytes(encoder));
        for (self.spans.values[0..self.spans.len], self.copies[0..self.copied]) |span, copy| try std.testing.expectEqualSlices(u8, copy, span);
    }
};
