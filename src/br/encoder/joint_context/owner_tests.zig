const std = @import("std");
const testing = std.testing;
const reuse = @import("../split_plan_reuse.zig");
const joint = @import("../literal_joint_context_split.zig");
const block = @import("../block_split_plan.zig");
const command = @import("../command_plan.zig");
const retained_model = @import("model.zig");

const Wire = struct { window_bits: u5 = 16 };
const Owner = reuse.Owner(Wire);
const options: joint.Options = .{ .max_tree_count = 2, .iterations = 1 };

fn fill(input: []u8) void {
    for (input, 0..) |*byte, index| byte.* = @intCast((index / 256 * 37 + index % 7) & 255);
}

fn sourcePlan(allocator: std.mem.Allocator) !block.Plan {
    return block.Plan.initCopy(allocator, &.{ 256, 256 }, &.{ 0, 1 }, 2, 512, 173);
}

fn rejectWithoutMatchingPlan(allocator: std.mem.Allocator, input: []const u8, commands: []const command.Command, selection: joint.Selection) !void {
    var owner = Owner.init(input, commands, reuse.budget_bytes);
    defer owner.deinit(allocator);
    const source = try sourcePlan(allocator);
    var source_owned = true;
    defer if (source_owned) source.deinit(allocator);
    try testing.expect(!owner.publishJointModel(input, commands, source, selection.model));
    try testing.expect(owner.publishLiteral(input, commands, source));
    source_owned = false;
    try testing.expect(!owner.publishJointModel(input, commands, source, selection.model));
    try testing.expect(owner.publishJoint(input, commands, source, null));
    try testing.expect(!owner.publishJointModel(input, commands, source, selection.model));
    const cached_null = owner.getJoint(input, commands, source).?;
    try testing.expect(cached_null.plan == null and cached_null.model == null);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_null_hits);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_cap_refusals);

    var foreign = Owner.init(input, commands, reuse.budget_bytes);
    defer foreign.deinit(allocator);
    const other_source = try sourcePlan(allocator);
    var other_source_owned = true;
    defer if (other_source_owned) other_source.deinit(allocator);
    try testing.expect(foreign.publishLiteral(input, commands, other_source));
    other_source_owned = false;
    const other_plan = try selection.plan.clone(allocator, input.len);
    var other_plan_owned = true;
    defer if (other_plan_owned) other_plan.deinit(allocator);
    try testing.expect(foreign.publishJoint(input, commands, other_source, other_plan));
    other_plan_owned = false;
    try testing.expect(!foreign.publishJointModel(input, commands, other_source, selection.model));
    const cached_foreign = foreign.getJoint(input, commands, other_source).?;
    try testing.expect(cached_foreign.plan != null and cached_foreign.model == null);
    try testing.expectEqual(@as(usize, 0), foreign.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 0), foreign.counters.joint_model_cap_refusals);
    try testing.expect(selection.model.matches(input, commands, &selection.plan));
}

fn rejectChangedKeys(owner: *Owner, input: []const u8, commands: []const command.Command, source: block.Plan, model: *retained_model.Model) !void {
    var input_copy: [512]u8 = undefined;
    @memcpy(&input_copy, input);
    var commands_copy: [1]command.Command = undefined;
    @memcpy(&commands_copy, commands);
    const hits = owner.counters.joint_hits;
    for ([_][]const u8{ &input_copy, input[0 .. input.len - 1] }) |changed| {
        try testing.expect(owner.getJoint(changed, commands, source) == null);
        try testing.expect(!owner.publishJointModel(changed, commands, source, model));
    }
    for ([_][]const command.Command{ &commands_copy, commands[0..0] }) |changed| {
        try testing.expect(owner.getJoint(input, changed, source) == null);
        try testing.expect(!owner.publishJointModel(input, changed, source, model));
    }
    var lengths_copy: [2]u32 = undefined;
    @memcpy(&lengths_copy, source.lengths);
    var types_copy: [2]u8 = undefined;
    @memcpy(&types_copy, source.types);
    var changed_sources = [_]block.Plan{source} ** 6;
    changed_sources[0].lengths = &lengths_copy;
    changed_sources[1].types = &types_copy;
    changed_sources[2].lengths.len -= 1;
    changed_sources[3].types.len -= 1;
    changed_sources[4].type_count += 1;
    changed_sources[5].estimated_bits += 1;
    for (changed_sources) |changed| {
        try testing.expect(owner.getJoint(input, commands, changed) == null);
        try testing.expect(!owner.publishJointModel(input, commands, changed, model));
    }
    try testing.expectEqual(hits, owner.counters.joint_hits);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_cap_refusals);
}

fn contracts() !void {
    var input: [512]u8 = undefined;
    fill(&input);
    const commands = [_]command.Command{.{ .insert_start = 0, .insert_len = input.len }};
    var tracker = testing.FailingAllocator.init(testing.allocator, .{});
    const allocator = tracker.allocator();
    var owner = Owner.init(&input, &commands, reuse.budget_bytes);
    defer owner.deinit(allocator);
    const source = try sourcePlan(allocator);
    var source_owned = true;
    defer if (source_owned) source.deinit(allocator);
    const selection = (try joint.chooseWithModelAlloc(allocator, &input, &commands, source, options)) orelse return error.TestUnexpectedResult;
    var plan_owned = true;
    var model_owned = true;
    defer if (plan_owned) selection.plan.deinit(allocator);
    defer if (model_owned) selection.model.deinit(allocator);
    try rejectWithoutMatchingPlan(allocator, &input, &commands, selection);

    const plan_bytes = try reuse.planRequestedBytes(source) + try reuse.jointRequestedBytes(selection.plan);
    const model_bytes = try selection.model.requestedBytes();
    const exact_plan_cap = @sizeOf(Owner) + plan_bytes;
    try testing.expect(exact_plan_cap < reuse.budget_bytes);
    try testing.expect(model_bytes > 0 and model_bytes <= reuse.model_budget_bytes);
    try testing.expectEqual(@as(usize, 64 * 1024), reuse.budget_bytes);
    try testing.expectEqual(@as(usize, 128 * 1024), reuse.model_budget_bytes);
    try testing.expectEqual(reuse.model_budget_bytes, owner.model_cap_bytes);
    owner = Owner.init(&input, &commands, exact_plan_cap);
    try testing.expect(owner.publishLiteral(&input, &commands, source));
    source_owned = false;
    try testing.expect(owner.publishJoint(&input, &commands, source, selection.plan));
    plan_owned = false;
    try rejectChangedKeys(&owner, &input, &commands, source, selection.model);
    const plan_only = owner.getJoint(&input, &commands, source).?;
    try testing.expect(plan_only.model == null);
    try testing.expectEqual(selection.plan.context_map.ptr, plan_only.plan.?.context_map.ptr);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_hits);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_hits);
    try testing.expectEqual(exact_plan_cap, owner.retainedRequestedBytes());
    try testing.expectEqual(plan_bytes, owner.counters.retained_payload_bytes);
    try testing.expectEqual(@as(usize, 0), owner.counters.retained_model_requested_bytes);
    try testing.expectEqual(plan_bytes + model_bytes, tracker.allocated_bytes - tracker.freed_bytes);

    const allocated_before = tracker.allocated_bytes;
    const freed_before = tracker.freed_bytes;
    owner.model_cap_bytes = model_bytes - 1;
    try testing.expect(!owner.publishJointModel(&input, &commands, source, selection.model));
    try testing.expect(selection.model.matches(&input, &commands, &selection.plan));
    try testing.expectEqual(model_bytes, try selection.model.requestedBytes());
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_cap_refusals);
    try testing.expectEqual(@as(usize, 0), owner.counters.cap_refusals);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 0), owner.counters.retained_model_requested_bytes);
    const refused = owner.getJoint(&input, &commands, source).?;
    try testing.expect(refused.plan != null and refused.model == null);
    try testing.expectEqual(@as(usize, 2), owner.counters.joint_hits);
    try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_hits);

    owner.model_cap_bytes = model_bytes;
    try testing.expect(owner.publishJointModel(&input, &commands, source, selection.model));
    model_owned = false;
    try testing.expect(!owner.publishJointModel(&input, &commands, source, selection.model));
    const captured = owner.getJoint(&input, &commands, source).?;
    try testing.expectEqual(@as(*const retained_model.Model, selection.model), captured.model.?);
    try testing.expect(captured.model.?.matches(&input, &commands, &captured.plan.?));
    try testing.expectEqual(@as(usize, 3), owner.counters.joint_hits);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_hits);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_cap_refusals);
    try testing.expectEqual(exact_plan_cap, owner.retainedRequestedBytes());
    try testing.expectEqual(plan_bytes, owner.counters.retained_payload_bytes);
    try testing.expectEqual(model_bytes, owner.counters.retained_model_requested_bytes);
    try testing.expectEqual(allocated_before, tracker.allocated_bytes);
    try testing.expectEqual(freed_before, tracker.freed_bytes);
    try testing.expectEqual(plan_bytes + model_bytes, tracker.allocated_bytes - tracker.freed_bytes);

    owner.deinit(allocator);
    const freed_after = tracker.freed_bytes;
    owner.deinit(allocator);
    try testing.expectEqual(freed_after, tracker.freed_bytes);
    try testing.expectEqual(tracker.allocated_bytes, tracker.freed_bytes);
    try testing.expect(!owner.active and owner.joint_model == null and owner.joint_plan == null and owner.literal_plan == null);
    try testing.expect(!owner.joint_ready and !owner.literal_ready);
    try testing.expectEqual(@as(usize, 0), owner.payload_bytes);
    try testing.expectEqual(@as(usize, 0), owner.retainedRequestedBytes());
    try testing.expectEqual(@as(usize, 0), owner.counters.retained_payload_bytes);
    try testing.expectEqual(@as(usize, 0), owner.counters.retained_model_requested_bytes);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_captures);
    try testing.expectEqual(@as(usize, 1), owner.counters.joint_model_cap_refusals);
}

/// Exercise producer failures after the source plan has already transferred to
/// its owner. Every failing allocation must leave a cleanable unpublished slot.
fn partialPublication(allocator: std.mem.Allocator, accept_model: bool) !void {
    var input: [512]u8 = undefined;
    fill(&input);
    const commands = [_]command.Command{.{ .insert_start = 0, .insert_len = input.len }};
    var owner = Owner.init(&input, &commands, reuse.budget_bytes);
    defer owner.deinit(allocator);
    const source = try sourcePlan(allocator);
    var source_owned = true;
    defer if (source_owned) source.deinit(allocator);
    try testing.expect(owner.publishLiteral(&input, &commands, source));
    source_owned = false;
    const selection = (joint.chooseWithModelAlloc(allocator, &input, &commands, source, options) catch |err| {
        try testing.expect(owner.getJoint(&input, &commands, source) == null);
        try testing.expect(owner.joint_model == null);
        try testing.expectEqual(@as(usize, 0), owner.counters.joint_model_captures);
        try testing.expectEqual(@as(usize, 0), owner.counters.retained_model_requested_bytes);
        return err;
    }) orelse return error.TestUnexpectedResult;
    var plan_owned = true;
    var model_owned = true;
    defer if (plan_owned) selection.plan.deinit(allocator);
    defer if (model_owned) selection.model.deinit(allocator);
    try testing.expect(owner.publishJoint(&input, &commands, source, selection.plan));
    plan_owned = false;
    const bytes = try selection.model.requestedBytes();
    owner.model_cap_bytes = if (accept_model) bytes else bytes - 1;
    const published = owner.publishJointModel(&input, &commands, source, selection.model);
    if (published) model_owned = false;
    try testing.expectEqual(accept_model, published);
    const cached = owner.getJoint(&input, &commands, source).?;
    try testing.expect(cached.plan != null);
    try testing.expectEqual(accept_model, cached.model != null);
    if (!published) {
        try testing.expect(selection.model.matches(&input, &commands, &selection.plan));
        try testing.expectEqual(@as(usize, 0), owner.counters.retained_model_requested_bytes);
    }
}

pub fn run() !void {
    try contracts();
    for ([_]bool{ false, true }) |accept_model|
        try testing.checkAllAllocationFailures(testing.allocator, partialPublication, .{accept_model});
}
