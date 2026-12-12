const std = @import("std");
const block_split_plan = @import("block_split_plan.zig");
const command_plan = @import("command_plan.zig");

pub const Options = struct {
    /// Minimum contiguous payload length in the original meta-block input.
    min_region_len: usize = 2048,
    /// Limit the number of qualifying input regions considered per meta-block.
    /// Zero disables the proposal.
    max_regions: u8 = 16,

    pub fn validate(self: Options) error{InvalidBlockPlan}!void {
        if (self.min_region_len == 0 or self.min_region_len > 1 << 24) return error.InvalidBlockPlan;
    }
};

const marker = ";base64,";
const max_blocks = 2 * @as(usize, std.math.maxInt(u8)) + 1;

const Span = struct {
    start: usize,
    end: usize,
};

const Scanner = struct {
    input: []const u8,
    min_region_len: usize,
    remaining: u8,
    position: usize = 0,

    fn init(input: []const u8, options: Options) Scanner {
        return .{ .input = input, .min_region_len = options.min_region_len, .remaining = options.max_regions };
    }

    fn next(self: *Scanner) ?Span {
        const min_span_len = marker.len + self.min_region_len;
        if (self.remaining == 0 or self.input.len < min_span_len) return null;
        const marker_starts = self.input[0 .. self.input.len - min_span_len + 1];
        while (std.mem.findScalarPos(u8, marker_starts, self.position, marker[0])) |position| {
            self.position = position + 1;
            if (!std.mem.eql(u8, self.input[position..][0..marker.len], marker)) continue;

            const start = position + marker.len;
            var end = start;
            while (end < self.input.len and isBase64(self.input[end])) : (end += 1) {}
            self.position = end;
            if (end - start < self.min_region_len) continue;

            self.remaining -= 1;
            return .{ .start = start, .end = end };
        }
        return null;
    }
};

fn isBase64(byte: u8) bool {
    return switch (byte) {
        'A'...'Z', 'a'...'z', '0'...'9', '+', '/' => true,
        else => false,
    };
}

pub fn hasRegion(input: []const u8, options: Options) bool {
    options.validate() catch return false;
    var scanner = Scanner.init(input, options);
    return scanner.next() != null;
}

/// Propose one literal type for marked Base64 payloads and one for the rest
/// of the emitted literals. Commands are read in output order. The insert
/// spans suffice to project the regions across LZ77 and dictionary copies.
/// The caller owns the returned plan and measures its encoded cost.
pub fn chooseAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    commands: []const command_plan.Command,
    options: Options,
) (std.mem.Allocator.Error || block_split_plan.Error)!?block_split_plan.Plan {
    try options.validate();
    if (options.max_regions == 0 or commands.len == 0) return null;

    var scanner = Scanner.init(input, options);
    var region = scanner.next();
    var block_ends: [max_blocks]usize = undefined;
    var block_count: usize = 0;
    var previous_insert_end: usize = 0;
    var literal_count: usize = 0;
    for (commands) |command| {
        const start = command.insert_start;
        if (start < previous_insert_end or start > input.len or command.insert_len > input.len - start)
            return error.InvalidBlockPlan;
        const end = start + command.insert_len;
        previous_insert_end = end;
        if (start == end) continue;

        while (region) |span| {
            if (span.start >= end) break;
            if (span.end > start) {
                const literal_start = literal_count + (@max(start, span.start) - start);
                const literal_end = literal_count + (@min(end, span.end) - start);

                // Copies can remove the entire gap between intersections.
                // Each input region adds at most one run of Base64 literals.
                if (block_count != 0 and block_ends[block_count - 1] == literal_start) {
                    block_ends[block_count - 1] = literal_end;
                } else {
                    if (literal_start != 0) {
                        block_ends[block_count] = literal_start;
                        block_count += 1;
                    }
                    block_ends[block_count] = literal_end;
                    block_count += 1;
                }
            }
            if (span.end >= end) break;
            region = scanner.next();
        }

        // The monotone, disjoint insert spans bound this sum by input.len.
        literal_count += command.insert_len;
    }

    if (block_count == 0) return null;
    if (block_ends[block_count - 1] < literal_count) {
        block_ends[block_count] = literal_count;
        block_count += 1;
    }
    if (block_count == 1) return null;
    return try planFromBlockEnds(allocator, block_ends[0..block_count], literal_count);
}

fn planFromBlockEnds(
    allocator: std.mem.Allocator,
    ends: []const usize,
    literal_count: usize,
) (std.mem.Allocator.Error || block_split_plan.Error)!block_split_plan.Plan {
    const lengths = try allocator.alloc(u32, ends.len);
    errdefer allocator.free(lengths);
    const types = try allocator.alloc(u8, ends.len);
    errdefer allocator.free(types);

    var start: usize = 0;
    for (ends, lengths, types, 0..) |end, *length, *block_type, index| {
        length.* = std.math.cast(u32, end - start) orelse return error.IntegerOverflow;
        block_type.* = @intCast(index % 2);
        start = end;
    }
    const plan: block_split_plan.Plan = .{
        .lengths = lengths,
        .types = types,
        .type_count = 2,
        .estimated_bits = 0,
    };
    try plan.validate(literal_count);
    return plan;
}

test "Brotli Base64 literals recognize the exact marker and stop at padding and punctuation" {
    const input = "data:x;Base64,RejectThis!data:y;base64,aZ09+/==trail;base64,AB-BA;base64,CD_EF;base64,GH";
    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const plan = (try chooseAlloc(std.testing.allocator, input, commands, .{ .min_region_len = 2 })).?;
    defer plan.deinit(std.testing.allocator);

    try std.testing.expectEqualSlices(u32, &.{
        "data:x;Base64,RejectThis!data:y;base64,".len, 6,
        "==trail;base64,".len,                         2,
        "-BA;base64,".len,                             2,
        "_EF;base64,".len,                             2,
    }, plan.lengths);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 0, 1, 0, 1, 0, 1 }, plan.types);
    try std.testing.expectEqual(@as(u16, 2), plan.type_count);
}

test "Brotli Base64 literals project inserts across static and LZ77 copies" {
    const input = ";base64,ABCDEFGHIJ=tail";
    const commands: []const command_plan.Command = &.{
        .{ .insert_start = 0, .insert_len = 10, .copy_len = 6, .has_copy = true, .source = .static, .dictionary_output_len = 4 },
        .{ .insert_start = 14, .insert_len = 2, .copy_len = 3, .has_copy = true },
        .{ .insert_start = 19, .insert_len = 4 },
    };
    const plan = (try chooseAlloc(std.testing.allocator, input, commands, .{ .min_region_len = 10 })).?;
    defer plan.deinit(std.testing.allocator);

    try std.testing.expectEqualSlices(u32, &.{ 8, 4, 4 }, plan.lengths);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 0 }, plan.types);
}

test "Brotli Base64 literals merge regions with only copies between them" {
    const input = ";base64,ABCD=;base64,EFGH!";
    const commands: []const command_plan.Command = &.{
        .{ .insert_start = 0, .insert_len = 0, .copy_len = 8, .has_copy = true, .source = .compound },
        .{ .insert_start = 8, .insert_len = 4, .copy_len = 9, .has_copy = true, .source = .compound },
        .{ .insert_start = 21, .insert_len = 5 },
    };
    const plan = (try chooseAlloc(std.testing.allocator, input, commands, .{ .min_region_len = 4 })).?;
    defer plan.deinit(std.testing.allocator);

    try std.testing.expectEqualSlices(u32, &.{ 8, 1 }, plan.lengths);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, plan.types);
}

test "Brotli Base64 literals cap qualifying raw regions in input order" {
    const input = ";base64,A!;base64,BC!;base64,DE!";
    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const options: Options = .{ .min_region_len = 2, .max_regions = 1 };
    const plan = (try chooseAlloc(std.testing.allocator, input, commands, options)).?;
    defer plan.deinit(std.testing.allocator);

    try std.testing.expectEqualSlices(u32, &.{ ";base64,A!;base64,".len, 2, "!;base64,DE!".len }, plan.lengths);
    const next_start = ";base64,A!;base64,BC!".len;
    const after_copied_region: []const command_plan.Command = &.{.{ .insert_start = next_start, .insert_len = input.len - next_start }};
    try std.testing.expect((try chooseAlloc(std.testing.failing_allocator, input, after_copied_region, options)) == null);
}

test "Brotli Base64 literals bound split size at the maximum region cap" {
    const input = ";base64,A!" ** 256;
    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const plan = (try chooseAlloc(std.testing.allocator, input, commands, .{ .min_region_len = 1, .max_regions = 255 })).?;
    defer plan.deinit(std.testing.allocator);

    try std.testing.expectEqual(max_blocks, plan.blockCount());
    try std.testing.expectEqual(@as(u32, 11), plan.lengths[plan.blockCount() - 1]);
    try plan.validate(input.len);
}

test "Brotli Base64 literals decline disabled and single-class plans without allocation" {
    const allocator = std.testing.failing_allocator;
    const input = ";base64,ABCD";
    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const base64_only: []const command_plan.Command = &.{.{ .insert_start = marker.len, .insert_len = 4 }};
    const options: Options = .{ .min_region_len = 4 };

    try std.testing.expect((try chooseAlloc(allocator, input, commands, .{})) == null);
    try std.testing.expect((try chooseAlloc(allocator, input, commands, .{ .min_region_len = 4, .max_regions = 0 })) == null);
    try std.testing.expect((try chooseAlloc(allocator, input, base64_only, options)) == null);
    try std.testing.expect((try chooseAlloc(allocator, input, &.{}, options)) == null);
    try std.testing.expectError(error.OutOfMemory, chooseAlloc(allocator, input, commands, options));

    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 1 });
    try std.testing.expectError(error.OutOfMemory, chooseAlloc(failing.allocator(), input, commands, options));
}

test "Brotli Base64 literals reject malformed insert geometry and option ranges" {
    const allocator = std.testing.failing_allocator;
    const input = ";base64,ABCD";
    const options: Options = .{ .min_region_len = 4 };
    const overlap: []const command_plan.Command = &.{ .{ .insert_start = 0, .insert_len = 10 }, .{ .insert_start = 9, .insert_len = 1 } };
    const reverse: []const command_plan.Command = &.{ .{ .insert_start = 1, .insert_len = 0 }, .{ .insert_start = 0, .insert_len = 1 } };
    const out_of_bounds: []const command_plan.Command = &.{.{ .insert_start = input.len + 1, .insert_len = 0 }};
    const overrun: []const command_plan.Command = &.{.{ .insert_start = 1, .insert_len = std.math.maxInt(usize) }};

    for ([_][]const command_plan.Command{ overlap, reverse, out_of_bounds, overrun }) |commands| {
        try std.testing.expectError(error.InvalidBlockPlan, chooseAlloc(allocator, input, commands, options));
    }
    try std.testing.expectError(error.InvalidBlockPlan, (Options{ .min_region_len = 0 }).validate());
    try std.testing.expectError(error.InvalidBlockPlan, (Options{ .min_region_len = (1 << 24) + 1 }).validate());
    try (Options{ .min_region_len = 1 << 24 }).validate();
}
