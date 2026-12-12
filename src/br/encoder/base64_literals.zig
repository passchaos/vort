const std = @import("std");
const block_split_plan = @import("block_split_plan.zig");
const command_plan = @import("command_plan.zig");

pub const Options = struct {
    /// Minimum contiguous payload length. By default it is measured within
    /// the current meta-block.
    min_region_len: usize = 2048,
    /// Limit the number of qualifying input regions considered per meta-block.
    /// Zero disables the proposal.
    max_regions: u8 = 16,
    /// Carry a partial marker or payload across data meta-block boundaries.
    cross_meta_blocks: bool = false,

    pub fn validate(self: Options) error{InvalidBlockPlan}!void {
        if (self.min_region_len == 0 or self.min_region_len > 1 << 24) return error.InvalidBlockPlan;
    }
};

const marker = ";base64,";
const max_regions = std.math.maxInt(u8);
const max_blocks = 2 * @as(usize, max_regions) + 1;

const Span = struct {
    start: usize,
    end: usize,
};

pub const Carry = struct {
    marker_len: std.math.IntFittingRange(0, marker.len - 1) = 0,
    /// Non-null after a complete marker. The length saturates at min_region_len.
    payload_len: ?u32 = null,
};

pub const Regions = struct {
    spans: [max_regions]Span = undefined,
    count: u8 = 0,
    ending: Carry = .{},

    pub fn hasRegions(self: *const Regions) bool {
        return self.count != 0;
    }

    fn append(self: *Regions, span: Span) void {
        self.spans[self.count] = span;
        self.count += 1;
    }

    fn items(self: *const Regions) []const Span {
        return self.spans[0..self.count];
    }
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
            const end = payloadEnd(self.input, start);
            self.position = end;
            if (end - start < self.min_region_len) continue;

            self.remaining -= 1;
            return .{ .start = start, .end = end };
        }
        return null;
    }
};

fn payloadEnd(input: []const u8, start: usize) usize {
    var end = start;
    while (end < input.len) : (end += 1) {
        switch (input[end]) {
            'A'...'Z', 'a'...'z', '0'...'9', '+', '/' => {},
            else => break,
        }
    }
    return end;
}

pub fn hasRegion(input: []const u8, options: Options) bool {
    options.validate() catch return false;
    var scanner = Scanner.init(input, options);
    return scanner.next() != null;
}

/// Scan one data meta-block. Pass the preceding block's ending state when
/// continuing with the same options. Invalid options yield empty regions and
/// reset the state. Each span covers only bytes in this block.
pub fn scanBlock(input: []const u8, options: Options, entering: Carry) Regions {
    options.validate() catch return .{};
    var regions: Regions = .{};
    if (!options.cross_meta_blocks) {
        var scanner = Scanner.init(input, options);
        while (scanner.next()) |span| regions.append(span);
        return regions;
    }

    var carry = entering;
    var position: usize = 0;
    while (position < input.len) {
        if (carry.payload_len) |previous_len| {
            const end = payloadEnd(input, position);
            const fragment_len = end - position;
            const run_len = @min(options.min_region_len, @as(usize, previous_len) +| fragment_len);
            if (fragment_len != 0 and run_len == options.min_region_len and regions.count < options.max_regions) {
                regions.append(.{ .start = position, .end = end });
            }
            if (end == input.len) {
                carry.payload_len = @intCast(run_len);
                break;
            }
            position = end;
            carry = .{};
        }

        if (carry.marker_len == 0) {
            position = std.mem.findScalarPos(u8, input, position, marker[0]) orelse break;
        }
        const byte = input[position];
        if (byte != marker[carry.marker_len]) {
            // Only the leading semicolon can start another marker.
            carry.marker_len = if (byte == marker[0]) 1 else 0;
        } else if (carry.marker_len == marker.len - 1) {
            carry = .{ .payload_len = 0 };
        } else {
            carry.marker_len += 1;
        }
        position += 1;
    }
    regions.ending = carry;
    return regions;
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
    return project(allocator, input.len, commands, &scanner);
}

const RegionCursor = struct {
    remaining: []const Span,

    fn next(self: *RegionCursor) ?Span {
        if (self.remaining.len == 0) return null;
        const span = self.remaining[0];
        self.remaining = self.remaining[1..];
        return span;
    }
};

/// Project regions scanned from the same meta-block onto the command inserts.
pub fn projectAlloc(
    allocator: std.mem.Allocator,
    input_len: usize,
    commands: []const command_plan.Command,
    regions: *const Regions,
) (std.mem.Allocator.Error || block_split_plan.Error)!?block_split_plan.Plan {
    var cursor: RegionCursor = .{ .remaining = regions.items() };
    return project(allocator, input_len, commands, &cursor);
}

fn project(
    allocator: std.mem.Allocator,
    input_len: usize,
    commands: []const command_plan.Command,
    regions: anytype,
) (std.mem.Allocator.Error || block_split_plan.Error)!?block_split_plan.Plan {
    var region = regions.next();
    var block_ends: [max_blocks]usize = undefined;
    var block_count: usize = 0;
    var previous_insert_end: usize = 0;
    var literal_count: usize = 0;
    for (commands) |command| {
        const start = command.insert_start;
        if (start < previous_insert_end or start > input_len or command.insert_len > input_len - start)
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
            region = regions.next();
        }

        // The monotone, disjoint insert spans bound this sum by input_len.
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

    const regions = scanBlock(input, options, .{});
    for ([_][]const command_plan.Command{ overlap, reverse, out_of_bounds, overrun }) |commands| {
        try std.testing.expectError(error.InvalidBlockPlan, chooseAlloc(allocator, input, commands, options));
        try std.testing.expectError(error.InvalidBlockPlan, projectAlloc(allocator, input.len, commands, &regions));
    }
    try std.testing.expectError(error.InvalidBlockPlan, (Options{ .min_region_len = 0 }).validate());
    try std.testing.expectError(error.InvalidBlockPlan, (Options{ .min_region_len = (1 << 24) + 1 }).validate());
    try (Options{ .min_region_len = 1 << 24 }).validate();
}

test "Brotli Base64 literals carry the marker and qualifying payload at every split" {
    const input = ";;base64,ABCDEFGH=tail";
    const start = 1 + marker.len;
    const end = start + "ABCDEFGH".len;
    const options: Options = .{ .min_region_len = 5, .cross_meta_blocks = true };

    for (0..input.len + 1) |split| {
        const first = scanBlock(input[0..split], options, .{});
        const second = scanBlock(input[split..], options, first.ending);
        if (split >= start + options.min_region_len) {
            try std.testing.expectEqualSlices(Span, &.{.{ .start = start, .end = @min(split, end) }}, first.items());
        } else {
            try std.testing.expect(!first.hasRegions());
        }
        if (split < end) {
            try std.testing.expectEqualSlices(Span, &.{.{ .start = @max(start, split) - split, .end = end - split }}, second.items());
        } else {
            try std.testing.expect(!second.hasRegions());
        }
        try std.testing.expectEqual(Carry{}, second.ending);
    }
}

test "Brotli Base64 literals carry scanning past the per-block region cap" {
    const options: Options = .{ .min_region_len = 3, .max_regions = 1, .cross_meta_blocks = true };
    const first = scanBlock(";base64,AB", options, .{});
    try std.testing.expect(!first.hasRegions());
    try std.testing.expectEqual(Carry{ .payload_len = 2 }, first.ending);

    const second = scanBlock("C=;base64,DEF!;base", options, first.ending);
    try std.testing.expectEqualSlices(Span, &.{.{ .start = 0, .end = 1 }}, second.items());
    try std.testing.expectEqual(Carry{ .marker_len = ";base".len }, second.ending);

    const third = scanBlock("64,XYZ;Base64,AAAA!;base64,LM", options, second.ending);
    try std.testing.expectEqualSlices(Span, &.{.{ .start = 3, .end = 6 }}, third.items());
    try std.testing.expectEqual(Carry{ .payload_len = 2 }, third.ending);

    const fourth = scanBlock("NOPQ", options, third.ending);
    try std.testing.expectEqualSlices(Span, &.{.{ .start = 0, .end = 4 }}, fourth.items());
    try std.testing.expectEqual(Carry{ .payload_len = 3 }, fourth.ending);

    const padded = scanBlock("=unmarked", options, fourth.ending);
    try std.testing.expect(!padded.hasRegions());
    try std.testing.expectEqual(Carry{}, padded.ending);
}

test "Brotli Base64 literals finish with the same carry under different partitions and caps" {
    const inputs = [_][]const u8{
        ";base64,AB;ba;base64,CD!;base64,EF;bas",
        ";base64,AB;base64,EF",
        ";base64,AB;ba;base64,CD==;base64,EFGHIJKLMNOP",
        ";base64,AB;ba;base64,CD==;base64,",
    };
    const expected = [_]Carry{
        .{ .marker_len = ";bas".len },
        .{ .payload_len = 2 },
        .{ .payload_len = 3 },
        .{ .payload_len = 0 },
    };

    for ([_]u8{ 0, 1, max_regions }) |cap| {
        const options: Options = .{ .min_region_len = 3, .max_regions = cap, .cross_meta_blocks = true };
        for (inputs, expected) |input, ending| {
            for (0..input.len + 1) |split| {
                const first = scanBlock(input[0..split], options, .{});
                const second = scanBlock(input[split..], options, first.ending);
                try std.testing.expectEqual(ending, second.ending);
                try std.testing.expect(first.count <= cap);
                try std.testing.expect(second.count <= cap);
            }
            var carry: Carry = .{};
            for (0..input.len) |index| {
                carry = scanBlock(input[index..][0..1], options, carry).ending;
            }
            try std.testing.expectEqual(ending, carry);
        }
    }
}

test "Brotli Base64 literals preserve default projection and failures for pre-scanned regions" {
    const input = "CD=tail;Base64,ABC!;base64,12345!?;base64,+++//";
    const options: Options = .{ .min_region_len = 3, .max_regions = 1 };
    const entering: Carry = .{ .payload_len = 3 };
    const ordinary = scanBlock(input, options, entering);
    try std.testing.expectEqual(Carry{}, ordinary.ending);
    try std.testing.expectEqual(hasRegion(input, options), ordinary.hasRegions());

    var cross = options;
    cross.cross_meta_blocks = true;
    const carried = scanBlock(input, cross, .{});
    try std.testing.expectEqualSlices(Span, ordinary.items(), carried.items());

    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const allocator = std.testing.allocator;
    const expected = (try chooseAlloc(allocator, input, commands, options)).?;
    defer expected.deinit(allocator);
    const projected = (try projectAlloc(allocator, input.len, commands, &ordinary)).?;
    defer projected.deinit(allocator);
    try std.testing.expectEqualSlices(u32, expected.lengths, projected.lengths);
    try std.testing.expectEqualSlices(u8, expected.types, projected.types);
    try std.testing.expectEqual(expected.type_count, projected.type_count);
    try std.testing.expectEqual(expected.estimated_bits, projected.estimated_bits);

    try std.testing.expectError(error.OutOfMemory, projectAlloc(std.testing.failing_allocator, input.len, commands, &ordinary));
    var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 1 });
    try std.testing.expectError(error.OutOfMemory, projectAlloc(failing.allocator(), input.len, commands, &ordinary));

    cross.min_region_len = std.math.maxInt(usize);
    const invalid = scanBlock(input, cross, entering);
    try std.testing.expect(!invalid.hasRegions());
    try std.testing.expectEqual(Carry{}, invalid.ending);
}

test "Brotli Base64 literals project the largest carried region set" {
    const input = ";base64,A!" ** max_regions ++ ";base64,BCD";
    const options: Options = .{ .min_region_len = 1, .max_regions = max_regions, .cross_meta_blocks = true };
    const regions = scanBlock(input, options, .{});
    try std.testing.expectEqual(max_regions, regions.count);
    try std.testing.expectEqual(Carry{ .payload_len = 1 }, regions.ending);

    const commands: []const command_plan.Command = &.{.{ .insert_start = 0, .insert_len = input.len }};
    const plan = (try projectAlloc(std.testing.allocator, input.len, commands, &regions)).?;
    defer plan.deinit(std.testing.allocator);
    try std.testing.expectEqual(max_blocks, plan.blockCount());
    try std.testing.expectEqual(@as(u32, 1 + ";base64,BCD".len), plan.lengths[plan.blockCount() - 1]);
    try plan.validate(input.len);
}
