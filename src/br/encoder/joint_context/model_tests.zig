const std = @import("std");
const testing = std.testing;
const joint = @import("../literal_joint_context_split.zig");
const model = @import("model.zig");
const command_plan = @import("../command_plan.zig");
const block_plan = @import("../block_split_plan.zig");
const literal_plan = @import("../literal_entropy_plan.zig");
const literal_context = @import("../literal_context.zig");
const context_map = @import("../dynamic_context_map.zig");

fn blocks(lengths: []const u32, types: []const u8, count: u16) block_plan.Plan {
    return .{ .lengths = @constCast(lengths), .types = @constCast(types), .type_count = count, .estimated_bits = 173 };
}

fn fill(input: []u8, profile: usize) void {
    var state: u32 = 0x91431921;
    for (input, 0..) |*byte, index| {
        state = state *% 1664525 +% 1013904223;
        byte.* = switch (profile) {
            0 => @intCast((index / 256 * 37 + index % 7) & 255),
            1 => @truncate(state >> 24),
            2 => "\n pub fn run() { return value + 17; }\n"[index % 37],
            else => @intCast((index * 37) & 255),
        };
    }
}

fn expectPlan(a: literal_plan.Plan, b: literal_plan.Plan) !void {
    try testing.expectEqualDeep(a.block_plan, b.block_plan);
    try testing.expectEqualSlices(u2, a.context_modes, b.context_modes);
    try testing.expectEqualSlices(u8, a.context_map, b.context_map);
    try testing.expectEqual(a.tree_count, b.tree_count);
}

fn expectModel(input: []const u8, commands: []const command_plan.Command, selection: joint.Selection) !void {
    const plan = &selection.plan;
    const retained = selection.model;
    try testing.expect(retained.matches(input, commands, plan));
    try testing.expectEqual(plan.tree_count, retained.tree_count);
    try testing.expectEqual(retained.tree_count, retained.alphabetSlice().len);
    try testing.expectEqual(retained.tree_count, retained.lengthSlice().len);
    try testing.expect(try retained.requestedBytes() <= model.max_requested_bytes);
    const counts = try testing.allocator.alloc([256]u32, plan.tree_count);
    defer testing.allocator.free(counts);
    @memset(counts, @splat(0));
    var index: usize = 0;
    var block: usize = 0;
    var end: usize = plan.block_plan.lengths[0];
    for (commands) |command| {
        for (input[command.insert_start..][0..command.insert_len], command.insert_start..) |symbol, position| {
            while (index == end) {
                block += 1;
                end += plan.block_plan.lengths[block];
            }
            const block_type = plan.block_plan.types[block];
            const previous = if (position == 0) 0 else input[position - 1];
            const second_previous = if (position < 2) 0 else input[position - 2];
            const context = literal_context.valueClustered(plan.context_modes[block_type], previous, second_previous);
            const tree = try plan.treeFor(block_type, context);
            counts[tree][symbol] += 1;
            index += 1;
        }
    }
    try testing.expectEqual(index, retained.literal_count);
    var payload_bits: u64 = 0;
    for (counts, retained.alphabetSlice(), retained.lengthSlice()) |*frequencies, *actual_alphabet, *actual_lengths| {
        var alphabet: model.Alphabet = undefined;
        try command_plan.alphabetFromFrequenciesInto(256, &alphabet, frequencies);
        const lengths = try alphabet.codeLengths(frequencies);
        try testing.expectEqual(alphabet.len, actual_alphabet.len);
        try testing.expectEqualSlices(u16, alphabet.symbols[0..alphabet.len], actual_alphabet.symbols[0..actual_alphabet.len]);
        try testing.expectEqualSlices(u4, &lengths, actual_lengths);
        for (frequencies, lengths) |frequency, length| payload_bits += @as(u64, frequency) * length;
    }
    try testing.expectEqual(payload_bits, retained.literal_payload_bits);
    const map = try context_map.choose(testing.allocator, plan.context_map, plan.tree_count);
    defer map.deinit(testing.allocator);
    const actual_map = &retained.context_map;
    inline for (.{ "use_mtf", "rle_prefix", "tree_count", "map_len", "alphabet_size", "bit_cost" }) |field|
        try testing.expectEqual(@field(map, field), @field(actual_map, field));
    try testing.expectEqualSlices(context_map.Token, map.tokens, actual_map.tokens);
    try testing.expectEqualSlices(u32, &map.frequencies, &actual_map.frequencies);
    try testing.expectEqualSlices(u4, &map.lengths, &actual_map.lengths);
    try testing.expectEqual(map.alphabet.len, actual_map.alphabet.len);
    try testing.expectEqualSlices(u16, map.alphabet.symbols[0..map.alphabet.len], actual_map.alphabet.symbols[0..actual_map.alphabet.len]);
}

fn compare(input: []const u8, commands: []const command_plan.Command, temporal: block_plan.Plan, options: joint.Options) !bool {
    const original = try joint.chooseAlloc(testing.allocator, input, commands, temporal, options);
    defer if (original) |plan| plan.deinit(testing.allocator);
    const selected = try joint.chooseWithModelAlloc(testing.allocator, input, commands, temporal, options);
    defer if (selected) |selection| selection.deinit(testing.allocator);
    try testing.expectEqual(original != null, selected != null);
    if (selected) |selection| {
        try expectPlan(original.?, selection.plan);
        try expectModel(input, commands, selection);
        return true;
    }
    return false;
}

test "joint retained model reproduces oracle modes assignments trees payload and map" {
    var input: [2048]u8 = undefined;
    const commands = [_]command_plan.Command{
        .{ .insert_start = 0, .insert_len = 512 },
        .{ .insert_start = 1024, .insert_len = 1024 },
    };
    const temporal = blocks(&.{ 512, 256, 256, 512 }, &.{ 0, 1, 2, 0 }, 3);
    var winners: usize = 0;
    for (0..4) |profile| {
        fill(&input, profile);
        for ([_]u16{ 2, 8, 64 }) |tree_count|
            winners += @intFromBool(try compare(&input, &commands, temporal, .{ .max_tree_count = tree_count, .iterations = 2 }));
    }
    try testing.expect(winners >= 6);
}

test "joint retained model exact duplicate and loss bounds prune without changing the oracle winner" {
    var input: [2048]u8 = undefined;
    const options: joint.Options = .{ .max_tree_count = 64, .iterations = 3 };
    var total: joint.testing.PruneCounts = .{};
    for (0..5) |profile| {
        fill(&input, profile);
        // Two distinct single-literal contexts give both seeds the exact same
        // two-tree assignment, ensuring a duplicate winner without heuristics.
        const source = if (profile == 4) input[0..2] else input[0..];
        const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = source.len }};
        const temporal = if (profile == 4) blocks(&.{ 1, 1 }, &.{ 0, 1 }, 2) else blocks(&.{ 512, 512, 512, 512 }, &.{ 0, 1, 2, 0 }, 3);
        var counts: joint.testing.PruneCounts = .{};
        const original = try joint.chooseAlloc(testing.allocator, source, &commands, temporal, options);
        defer if (original) |plan| plan.deinit(testing.allocator);
        const selected = try joint.testing.chooseCountedAlloc(testing.allocator, source, &commands, temporal, options, &counts);
        defer if (selected) |selection| selection.deinit(testing.allocator);
        try testing.expectEqual(original != null, selected != null);
        if (selected) |selection| {
            try expectPlan(original.?, selection.plan);
            try expectModel(source, &commands, selection);
        }
        if (profile == 4) try testing.expectEqual(@as(usize, 1), counts.duplicate_models);
        total.duplicate_models += counts.duplicate_models;
        total.bound_candidates += counts.bound_candidates;
        total.remaining_tree_scores += counts.remaining_tree_scores;
        std.debug.print("joint exact pruning profile={d} duplicates={d} bounded={d} remaining_trees={d}\n", .{
            profile, counts.duplicate_models, counts.bound_candidates, counts.remaining_tree_scores,
        });
    }
    try testing.expect(total.duplicate_models > 0);
    try testing.expect(total.bound_candidates > 0);
    try testing.expect(total.remaining_tree_scores > 0);
}

test "joint retained model pointer and shape keys survive plan moves and reject stale borrows" {
    var input: [512]u8 = undefined;
    fill(&input, 0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const selection = (try joint.chooseWithModelAlloc(testing.allocator, &input, &commands, blocks(&.{ 256, 256 }, &.{ 0, 1 }, 2), .{ .max_tree_count = 8 })) orelse return error.TestUnexpectedResult;
    defer selection.deinit(testing.allocator);
    const moved = selection.plan;
    try testing.expect(selection.model.matches(&input, &commands, &moved));
    const copied_input = try testing.allocator.dupe(u8, &input);
    defer testing.allocator.free(copied_input);
    const copied_commands = try testing.allocator.dupe(command_plan.Command, &commands);
    defer testing.allocator.free(copied_commands);
    try testing.expect(!selection.model.matches(copied_input, &commands, &moved));
    try testing.expect(!selection.model.matches(input[0 .. input.len - 1], &commands, &moved));
    try testing.expect(!selection.model.matches(&input, copied_commands, &moved));
    try testing.expect(!selection.model.matches(&input, commands[0..0], &moved));
    const cloned = try moved.clone(testing.allocator, input.len);
    defer cloned.deinit(testing.allocator);
    inline for (.{ "lengths", "types" }) |field| {
        var changed = moved;
        @field(changed.block_plan, field) = @field(cloned.block_plan, field);
        try testing.expect(!selection.model.matches(&input, &commands, &changed));
        @field(changed.block_plan, field) = @field(moved.block_plan, field)[0 .. @field(moved.block_plan, field).len - 1];
        try testing.expect(!selection.model.matches(&input, &commands, &changed));
    }
    inline for (.{ "context_modes", "context_map" }) |field| {
        var changed = moved;
        @field(changed, field) = @field(cloned, field);
        try testing.expect(!selection.model.matches(&input, &commands, &changed));
        @field(changed, field) = @field(moved, field)[0 .. @field(moved, field).len - 1];
        try testing.expect(!selection.model.matches(&input, &commands, &changed));
    }
    var changed = moved;
    changed.block_plan.type_count += 1;
    try testing.expect(!selection.model.matches(&input, &commands, &changed));
    changed = moved;
    changed.tree_count += 1;
    try testing.expect(!selection.model.matches(&input, &commands, &changed));
    changed = moved;
    changed.block_plan.estimated_bits += 1;
    try testing.expect(!selection.model.matches(&input, &commands, &changed));
}

test "joint retained model supports maximum geometry and preserves strict tie null result" {
    var input: [model.max_input]u8 = undefined;
    fill(&input, 0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const lengths: [16]u32 = @splat(input.len / 16);
    var types: [16]u8 = undefined;
    for (&types, 0..) |*value, index| value.* = @intCast(index);
    try testing.expect(try compare(&input, &commands, blocks(&lengths, &types, 16), .{ .max_block_types = 16, .max_tree_count = 64, .iterations = 1 }));
    @memset(&input, 0);
    try testing.expect(!try compare(&input, &commands, blocks(&lengths, &types, 16), .{ .max_block_types = 16, .max_tree_count = 64, .iterations = 1 }));
    try testing.expect(!try compare(&input, &commands, blocks(&.{input.len}, &.{0}, 1), .{}));
}

test "joint retained model requested heap accounting and scratch admission are exact" {
    var input: [512]u8 = undefined;
    fill(&input, 0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const temporal = blocks(&.{ 256, 256 }, &.{ 0, 1 }, 2);
    const requested = try joint.directScratchRequestedBytes(2, 8, true);
    const ordinary = try joint.directScratchRequestedBytes(2, 8, false);
    try testing.expectEqual(@as(usize, 16) * (@sizeOf(model.Alphabet) + @sizeOf([256]u4)), requested - ordinary);
    var tracker = testing.FailingAllocator.init(testing.allocator, .{});
    const selection = (try joint.chooseWithModelAlloc(tracker.allocator(), &input, &commands, temporal, .{ .max_tree_count = 8, .scratch_budget_bytes = requested })) orelse return error.TestUnexpectedResult;
    const plan_bytes = selection.plan.block_plan.lengths.len * @sizeOf(u32) + selection.plan.block_plan.types.len * @sizeOf(u8) +
        selection.plan.context_modes.len * @sizeOf(u2) + selection.plan.context_map.len * @sizeOf(u8);
    try testing.expectEqual(try selection.model.requestedBytes() + plan_bytes, tracker.allocated_bytes - tracker.freed_bytes);
    selection.deinit(tracker.allocator());
    try testing.expectEqual(tracker.allocated_bytes, tracker.freed_bytes);
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectError(error.ScratchBudgetExceeded, joint.chooseWithModelAlloc(failing.allocator(), &input, &commands, temporal, .{ .max_tree_count = 8, .scratch_budget_bytes = requested - 1 }));
    try testing.expectError(error.ScratchBudgetExceeded, joint.chooseAlloc(failing.allocator(), &input, &commands, temporal, .{ .max_tree_count = 8, .scratch_budget_bytes = ordinary - 1 }));
    try testing.expect(!failing.has_induced_failure);
    try testing.expectError(error.IntegerOverflow, joint.directScratchRequestedBytes(std.math.maxInt(usize), 64, true));
    try testing.expectError(error.IntegerOverflow, joint.directScratchRequestedBytes(std.math.maxInt(usize) / 64, 64, false));
    try testing.expectError(error.IntegerOverflow, model.storageRequestedBytes(std.math.maxInt(usize), 0, 0));
    try testing.expectError(error.IntegerOverflow, model.storageRequestedBytes(0, std.math.maxInt(usize), 0));
    try testing.expectError(error.IntegerOverflow, model.storageRequestedBytes(0, 0, std.math.maxInt(usize)));
    try testing.expect(try model.storageRequestedBytes(64, 64, 16 * 64) < model.max_requested_bytes);
}

test "joint retained model rejects unsupported options before allocation and validates input" {
    var input: [model.max_input + 1]u8 = @splat(0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = 512 }};
    const temporal = blocks(&.{ 256, 256 }, &.{ 0, 1 }, 2);
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    const allocator = failing.allocator();
    for ([_]joint.Options{ .{ .max_block_types = 17 }, .{ .max_tree_count = 65 }, .{ .max_tree_count = 1 }, .{ .max_tree_count = 0 }, .{ .max_block_types = 0 }, .{ .iterations = 0 } }) |options|
        try testing.expectError(error.InvalidOptions, joint.chooseWithModelAlloc(allocator, input[0..512], &commands, temporal, options));
    try testing.expectError(error.InvalidOptions, joint.chooseWithModelAlloc(allocator, &input, &commands, temporal, .{}));
    var too_many_types = temporal;
    too_many_types.type_count = 17;
    try testing.expectError(error.InvalidOptions, joint.chooseWithModelAlloc(allocator, input[0..512], &commands, too_many_types, .{}));
    const invalid = [_]command_plan.Command{.{ .insert_start = 513, .insert_len = 1 }};
    try testing.expectError(error.InvalidInput, joint.chooseWithModelAlloc(allocator, input[0..512], &invalid, temporal, .{}));
    try testing.expectError(error.InvalidBlockPlan, joint.chooseWithModelAlloc(allocator, input[0..512], &commands, blocks(&.{511}, &.{0}, 1), .{}));
    try testing.expectEqual(@as(?joint.Selection, null), try joint.chooseWithModelAlloc(allocator, input[0..512], &commands, temporal, .{ .max_block_types = 1 }));
    try testing.expect(!failing.has_induced_failure);
}

test "joint retained model constructor cap and ownership rejection leave borrowed allocations intact" {
    var input: [512]u8 = undefined;
    fill(&input, 0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const selection = (try joint.chooseWithModelAlloc(testing.allocator, &input, &commands, blocks(&.{ 256, 256 }, &.{ 0, 1 }, 2), .{ .max_tree_count = 2 })) orelse return error.TestUnexpectedResult;
    defer selection.deinit(testing.allocator);
    const oversized = try testing.allocator.alloc(context_map.Token, model.max_requested_bytes / @sizeOf(context_map.Token));
    defer testing.allocator.free(oversized);
    var map = selection.model.context_map;
    map.tokens = oversized;
    var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    try testing.expectError(error.InvalidOptions, model.Model.initOwned(failing.allocator(), &input, &commands, &selection.plan, selection.model.alphabets, selection.model.lengths, input.len, selection.model.literal_payload_bits, map));
    try testing.expectError(error.InvalidOptions, model.Model.initOwned(failing.allocator(), &input, &commands, &selection.plan, selection.model.alphabets, selection.model.lengths[0..1], input.len, selection.model.literal_payload_bits, selection.model.context_map));
    try testing.expect(!failing.has_induced_failure);
    try expectModel(&input, &commands, selection);
}

test "joint retained model cleans every partial allocation including winner replacements and null results" {
    const Test = struct {
        fn run(allocator: std.mem.Allocator, input: []const u8, commands: []const command_plan.Command, temporal: block_plan.Plan) !void {
            const result = try joint.chooseWithModelAlloc(allocator, input, commands, temporal, .{ .max_tree_count = 4, .iterations = 1 });
            if (result) |selection| selection.deinit(allocator);
        }
    };
    var input: [512]u8 = undefined;
    fill(&input, 0);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = input.len }};
    const temporal = blocks(&.{ 256, 256 }, &.{ 0, 1 }, 2);
    try testing.checkAllAllocationFailures(testing.allocator, Test.run, .{ input[0..], commands[0..], temporal });
    @memset(&input, 0);
    try testing.checkAllAllocationFailures(testing.allocator, Test.run, .{ input[0..], commands[0..], temporal });
}
