const std = @import("std");
const block_split_plan = @import("block_split_plan.zig");
const command_plan = @import("command_plan.zig");
const complex_prefix = @import("complex_prefix.zig");
const dynamic_context_map = @import("dynamic_context_map.zig");
const histogram_model = @import("histogram_model.zig");
const literal_context = @import("literal_context.zig");
const literal_entropy_plan = @import("literal_entropy_plan.zig");

const Histogram = histogram_model.Histogram(256);
const kernels = @import("joint_context/kernels.zig");
const joint_assignment = @import("joint_context/assignment.zig");
const retained_model = @import("joint_context/model.zig");
const contexts_per_type = literal_entropy_plan.contexts_per_type;

pub const Options = struct {
    max_block_types: u8 = 8,
    max_tree_count: u16 = 64,
    iterations: u8 = 3,
    scratch_budget_bytes: usize = 4 * 1024 * 1024,
};

pub const Error = error{
    InvalidOptions,
    InvalidInput,
    ScratchBudgetExceeded,
    IntegerOverflow,
    SymbolOutOfRange,
    CountOverflow,
    TotalOverflow,
    InvalidHuffmanCode,
};

const ChooseError = std.mem.Allocator.Error || block_split_plan.Error || literal_entropy_plan.Error || Error;

pub const Selection = struct {
    plan: literal_entropy_plan.Plan,
    model: *retained_model.Model,

    pub fn deinit(self: Selection, allocator: std.mem.Allocator) void {
        self.model.deinit(allocator);
        self.plan.deinit(allocator);
    }
};

/// Direct reusable array requests only. Winner arrays are counted while used as
/// scratch, even though they later transfer to Model. Nested tree/map-planner
/// transient allocations, retained map tokens, and final Plan/Model descriptor
/// and plan-slice output allocations are excluded. This admission estimate is
/// not a hard total working-memory cap; the outer budget allocator enforces that.
pub fn directScratchRequestedBytes(type_count: usize, requested_max_trees: usize, retain_model: bool) error{IntegerOverflow}!usize {
    const context_count = std.math.mul(usize, type_count, contexts_per_type) catch return error.IntegerOverflow;
    const max_trees = @min(requested_max_trees, context_count);
    const context_size = @sizeOf(Histogram) + @sizeOf(joint_assignment.SparseView) +
        @sizeOf(kernels.TreeMove) + @sizeOf(u16) + 3 * @sizeOf(u8);
    const tree_size = @sizeOf(Histogram) + @sizeOf([256]u16) +
        (if (retain_model) 2 * (@sizeOf(retained_model.Alphabet) + @sizeOf([256]u4)) else @as(usize, 0));
    var bytes: usize = 0;
    for ([_]usize{ context_count, max_trees, type_count }, [_]usize{ context_size, tree_size, @sizeOf(u2) + @sizeOf(u64) }) |count, size| {
        const allocation = std.math.mul(usize, count, size) catch return error.IntegerOverflow;
        bytes = std.math.add(usize, bytes, allocation) catch return error.IntegerOverflow;
    }
    return bytes;
}

/// Jointly select one RFC literal context mode per temporal block type, then
/// cluster every populated `(block_type, context)` histogram into one global
/// tree set. The returned plan owns all of its slices; exact complete-wire
/// arbitration remains the caller's final authority.
pub fn chooseAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    commands: []const command_plan.Command,
    block_plan: block_split_plan.Plan,
    options: Options,
) (std.mem.Allocator.Error || block_split_plan.Error || literal_entropy_plan.Error || Error)!?literal_entropy_plan.Plan {
    return chooseCore(false, false, allocator, input, commands, block_plan, options, {});
}

/// Same candidate order and strict score ties as chooseAlloc, retaining only
/// the scored winner. Input/commands and the returned plan remain immutable
/// borrows until Selection.deinit. Unsupported retention geometry is explicit.
pub fn chooseWithModelAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    commands: []const command_plan.Command,
    block_plan: block_split_plan.Plan,
    options: Options,
) ChooseError!?Selection {
    return chooseCore(true, false, allocator, input, commands, block_plan, options, {});
}

/// Explicit, caller-owned counters exist only in tests. Both public production
/// paths compile out instrumentation and perform no allocation for pruning.
pub const testing = if (@import("builtin").is_test) struct {
    pub const PruneCounts = struct {
        duplicate_models: usize = 0,
        bound_candidates: usize = 0,
        remaining_tree_scores: usize = 0,
    };

    pub fn chooseCountedAlloc(allocator: std.mem.Allocator, input: []const u8, commands: []const command_plan.Command, block_plan: block_split_plan.Plan, options: Options, counts: *PruneCounts) ChooseError!?Selection {
        return chooseCore(true, true, allocator, input, commands, block_plan, options, counts);
    }
} else struct {};

fn chooseCore(
    comptime retain_model: bool,
    comptime count_prunes: bool,
    allocator: std.mem.Allocator,
    input: []const u8,
    commands: []const command_plan.Command,
    block_plan: block_split_plan.Plan,
    options: Options,
    prune_counts: if (count_prunes) *testing.PruneCounts else void,
) ChooseError!?(if (retain_model) Selection else literal_entropy_plan.Plan) {
    if (retain_model and (input.len > retained_model.max_input or block_plan.type_count > retained_model.max_types or
        options.max_block_types > retained_model.max_types or options.max_tree_count > retained_model.max_trees))
        return error.InvalidOptions;
    if (options.max_block_types == 0 or options.max_tree_count < 2 or
        options.max_tree_count > literal_entropy_plan.max_tree_count or
        options.iterations == 0)
        return error.InvalidOptions;
    const literal_count = try countLiterals(input, commands);
    try block_plan.validate(literal_count);
    const type_count: usize = block_plan.type_count;
    if (type_count > options.max_block_types) return null;
    const context_count = std.math.mul(usize, type_count, contexts_per_type) catch
        return error.IntegerOverflow;
    const max_trees = @min(@as(usize, options.max_tree_count), context_count);
    const scratch_bytes = try directScratchRequestedBytes(type_count, options.max_tree_count, retain_model);
    if (scratch_bytes > options.scratch_budget_bytes) return error.ScratchBudgetExceeded;

    const contexts = try allocator.alloc(Histogram, context_count);
    defer allocator.free(contexts);
    const populated = try allocator.alloc(u16, context_count);
    defer allocator.free(populated);
    const assignment = try allocator.alloc(u8, context_count);
    defer allocator.free(assignment);
    const candidate_assignment = try allocator.alloc(u8, context_count);
    defer allocator.free(candidate_assignment);
    const best_assignment = try allocator.alloc(u8, context_count);
    defer allocator.free(best_assignment);
    const context_modes = try allocator.alloc(u2, type_count);
    defer allocator.free(context_modes);
    const best_mode_costs = try allocator.alloc(u64, type_count);
    defer allocator.free(best_mode_costs);
    const trees = try allocator.alloc(Histogram, max_trees);
    defer allocator.free(trees);
    const symbol_costs = try allocator.alloc([256]u16, max_trees);
    defer allocator.free(symbol_costs);
    const cost_matrix = @as([*]u16, @ptrCast(symbol_costs.ptr))[0 .. max_trees * 256];

    @memset(context_modes, 0);
    @memset(best_mode_costs, std.math.maxInt(u64));
    for (0..4) |mode_value| {
        clearHistograms(contexts);
        try collectHistograms(input, commands, block_plan, null, @intCast(mode_value), contexts);
        for (0..type_count) |block_type| {
            var cost: u64 = 0;
            for (contexts[block_type * contexts_per_type ..][0..contexts_per_type]) |*histogram| {
                if (histogram.total != 0) cost +|= histogram.populationCostQ8();
            }
            if (cost < best_mode_costs[block_type]) {
                best_mode_costs[block_type] = cost;
                context_modes[block_type] = @intCast(mode_value);
            }
        }
    }

    clearHistograms(contexts);
    try collectHistograms(input, commands, block_plan, context_modes, null, contexts);
    var populated_count: usize = 0;
    for (contexts, 0..) |*histogram, context_index| {
        if (histogram.total == 0) continue;
        populated[populated_count] = @intCast(context_index);
        populated_count += 1;
    }
    if (populated_count < 2) return null;

    // The sparse symbol list of a context is invariant across every
    // tree-count/seed/iteration candidate, so build it once here. Scanning all
    // 256 bins inside the assignment loop dominated the planner otherwise.
    const sparse_views = try allocator.alloc(joint_assignment.SparseView, context_count);
    defer allocator.free(sparse_views);
    for (populated[0..populated_count]) |context_index|
        sparse_views[context_index] = joint_assignment.sparseView(&contexts[context_index]);

    const requested_counts = [_]usize{ 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256 };
    const tree_moves = try allocator.alloc(kernels.TreeMove, context_count);
    defer allocator.free(tree_moves);
    var retention: if (retain_model) Retention else void = if (retain_model) try Retention.init(allocator, max_trees) else {};
    defer if (retain_model) retention.deinit(allocator);
    var best_score: u64 = std.math.maxInt(u64);
    var best_tree_count: usize = 0;
    for (requested_counts) |requested| {
        if (requested > max_trees or requested > populated_count) continue;
        seeds: for ([_]Seed{ .ordered, .interleaved }) |seed| {
            @memset(candidate_assignment, 0);
            for (populated[0..populated_count], 0..) |context_index, rank| {
                candidate_assignment[context_index] = @intCast(switch (seed) {
                    .ordered => rank * requested / populated_count,
                    .interleaved => rank % requested,
                });
            }
            kernels.aggregateTrees(contexts, candidate_assignment, requested, trees, literal_count);
            for (0..options.iterations) |_| {
                joint_assignment.prepare(trees[0..requested], cost_matrix[0 .. requested * 256], requested);
                var move_count: usize = 0;
                for (populated[0..populated_count]) |context_index| {
                    const best_tree = joint_assignment.chooseGroupedView(&contexts[context_index], &sparse_views[context_index], cost_matrix[0 .. requested * 256], requested, requested).tree;
                    const previous = candidate_assignment[context_index];
                    if (previous != best_tree) {
                        candidate_assignment[context_index] = @intCast(best_tree);
                        tree_moves[move_count] = .{
                            .context = @intCast(context_index),
                            .from = previous,
                            .to = @intCast(best_tree),
                        };
                        move_count += 1;
                    }
                }
                if (move_count == 0) break;
                // Re-aggregate only the contexts that changed tree. The
                // u32-bounded path keeps counts as exact disjoint sums, so
                // subtract/add reproduces a full aggregation bit-for-bit;
                // larger populations retain the checked full merge.
                if (literal_count <= std.math.maxInt(u32)) {
                    kernels.moveContexts(contexts, trees, tree_moves[0..move_count]);
                } else {
                    kernels.aggregateTrees(contexts, candidate_assignment, requested, trees, literal_count);
                }
            }

            var remap: [literal_entropy_plan.max_tree_count]u8 = @splat(0xff);
            var tree_count: usize = 0;
            for (trees[0..requested], 0..) |*tree, old_tree| {
                if (tree.total == 0) continue;
                remap[old_tree] = @intCast(tree_count);
                if (tree_count != old_tree) trees[tree_count] = tree.*;
                tree_count += 1;
            }
            if (tree_count < 2) continue;
            @memset(assignment, 0);
            for (populated[0..populated_count]) |context_index|
                assignment[context_index] = remap[candidate_assignment[context_index]];

            // Modes and histogram evidence are fixed for this call. The same
            // normalized assignment therefore reproduces the existing winner;
            // a strict tie cannot replace it, so do no tree or map work again.
            if (retain_model and tree_count == best_tree_count and std.mem.eql(u8, assignment, best_assignment)) {
                if (count_prunes) prune_counts.duplicate_models += 1;
                continue :seeds;
            }
            var score: u64 = 2 * type_count;
            var literal_payload_bits: u64 = 0;
            for (trees[0..tree_count], 0..) |*tree, tree_index| {
                if (retain_model) {
                    const bits = try treeBitCostInto(allocator, tree, &retention.trial_alphabets[tree_index], &retention.trial_lengths[tree_index]);
                    score +|= bits.total;
                    literal_payload_bits += bits.payload;
                } else score +|= try treeBitCost(allocator, tree);
                // Only complete exact tree costs are accumulated. Remaining
                // trees and the map have nonnegative costs, so equality already
                // loses the strict comparison. Partial trial buffers never win.
                if (retain_model and best_tree_count != 0 and score >= best_score) {
                    if (count_prunes) {
                        prune_counts.bound_candidates += 1;
                        prune_counts.remaining_tree_scores += tree_count - tree_index - 1;
                    }
                    continue :seeds;
                }
            }
            const map_plan = try dynamic_context_map.choose(allocator, assignment, tree_count);
            score +|= map_plan.bit_cost;
            if (retain_model) {
                if (score < best_score) {
                    retention.keep(allocator, map_plan, literal_payload_bits);
                } else map_plan.deinit(allocator);
            } else map_plan.deinit(allocator);
            if (score < best_score) {
                best_score = score;
                best_tree_count = tree_count;
                @memcpy(best_assignment, assignment);
            }
        }
    }
    if (best_tree_count < 2) return null;
    const plan = try literal_entropy_plan.Plan.initCopy(
        allocator,
        block_plan,
        context_modes,
        best_assignment,
        @intCast(best_tree_count),
        literal_count,
    );
    errdefer plan.deinit(allocator);
    if (retain_model) {
        const model = try retained_model.Model.initOwned(allocator, input, commands, &plan, retention.winner_alphabets, retention.winner_lengths, literal_count, retention.payload_bits, retention.map.?);
        retention.winner_alphabets = &.{};
        retention.winner_lengths = &.{};
        retention.map = null;
        return .{ .plan = plan, .model = model };
    }
    return plan;
}

const Retention = struct {
    trial_alphabets: []retained_model.Alphabet,
    trial_lengths: [][256]u4,
    winner_alphabets: []retained_model.Alphabet,
    winner_lengths: [][256]u4,
    map: ?dynamic_context_map.Plan = null,
    payload_bits: u64 = 0,

    fn init(allocator: std.mem.Allocator, capacity: usize) !Retention {
        const trial_alphabets = try allocator.alloc(retained_model.Alphabet, capacity);
        errdefer allocator.free(trial_alphabets);
        const trial_lengths = try allocator.alloc([256]u4, capacity);
        errdefer allocator.free(trial_lengths);
        const winner_alphabets = try allocator.alloc(retained_model.Alphabet, capacity);
        errdefer allocator.free(winner_alphabets);
        return .{
            .trial_alphabets = trial_alphabets,
            .trial_lengths = trial_lengths,
            .winner_alphabets = winner_alphabets,
            .winner_lengths = try allocator.alloc([256]u4, capacity),
        };
    }

    fn keep(self: *Retention, allocator: std.mem.Allocator, map: dynamic_context_map.Plan, payload_bits: u64) void {
        if (self.map) |previous| previous.deinit(allocator);
        self.map = map;
        self.payload_bits = payload_bits;
        std.mem.swap([]retained_model.Alphabet, &self.trial_alphabets, &self.winner_alphabets);
        std.mem.swap([][256]u4, &self.trial_lengths, &self.winner_lengths);
    }

    fn deinit(self: Retention, allocator: std.mem.Allocator) void {
        allocator.free(self.trial_alphabets);
        allocator.free(self.trial_lengths);
        allocator.free(self.winner_alphabets);
        allocator.free(self.winner_lengths);
        if (self.map) |map| map.deinit(allocator);
    }
};

const Seed = enum { ordered, interleaved };

fn countLiterals(input: []const u8, commands: []const command_plan.Command) Error!usize {
    var literal_count: usize = 0;
    for (commands) |command| {
        if (command.insert_start > input.len or command.insert_len > input.len - command.insert_start)
            return error.InvalidInput;
        literal_count = std.math.add(usize, literal_count, command.insert_len) catch
            return error.IntegerOverflow;
    }
    return literal_count;
}

fn clearHistograms(histograms: []Histogram) void {
    // Zero total marks an unused context; its counts are initialized on first touch.
    for (histograms) |*histogram| histogram.total = 0;
}

fn collectHistograms(
    input: []const u8,
    commands: []const command_plan.Command,
    block_plan: block_split_plan.Plan,
    context_modes: ?[]const u2,
    fixed_mode: ?u2,
    histograms: []Histogram,
) !void {
    var block_index: usize = 0;
    var block_end: usize = block_plan.lengths[0];
    var literal_index: usize = 0;
    for (commands) |command| {
        for (input[command.insert_start..][0..command.insert_len], command.insert_start..) |literal, position| {
            while (literal_index >= block_end) {
                block_index += 1;
                if (block_index >= block_plan.blockCount()) return error.InvalidInput;
                block_end = std.math.add(usize, block_end, block_plan.lengths[block_index]) catch
                    return error.IntegerOverflow;
            }
            const block_type: usize = block_plan.types[block_index];
            const mode = fixed_mode orelse context_modes.?[block_type];
            const previous = if (position == 0) 0 else input[position - 1];
            const second_previous = if (position < 2) 0 else input[position - 2];
            const context = literal_context.valueClustered(mode, previous, second_previous);
            const histogram = &histograms[block_type * contexts_per_type + context];
            if (histogram.total == 0) histogram.* = Histogram.init();
            try histogram.add(literal);
            literal_index += 1;
        }
    }
    if (block_index + 1 != block_plan.blockCount() or block_end != literal_index)
        return error.InvalidInput;
}

fn treeBitCost(allocator: std.mem.Allocator, histogram: *const Histogram) !u64 {
    var alphabet: retained_model.Alphabet = undefined;
    var lengths: [256]u4 = undefined;
    return (try treeBitCostInto(allocator, histogram, &alphabet, &lengths)).total;
}

fn treeBitCostInto(allocator: std.mem.Allocator, histogram: *const Histogram, alphabet: *retained_model.Alphabet, lengths: *[256]u4) !struct { total: u64, payload: u64 } {
    try command_plan.alphabetFromFrequenciesInto(256, alphabet, &histogram.counts);
    lengths.* = try alphabet.codeLengths(&histogram.counts);
    var payload_bits: u64 = 0;
    for (histogram.counts, lengths) |frequency, length|
        payload_bits += @as(u64, frequency) * length;
    if (alphabet.len <= 4) {
        return .{ .total = payload_bits + 4 + @as(u64, alphabet.len) * 8 + @intFromBool(alphabet.len == 4), .payload = payload_bits };
    }
    var highest: usize = 0;
    for (alphabet.symbols[0..alphabet.len]) |symbol| highest = @max(highest, symbol);
    return .{ .total = payload_bits + try complex_prefix.bitCost(allocator, 256, lengths, highest + 1), .payload = payload_bits };
}

test "joint literal clustering selects multiple global context trees" {
    var payload: [4096]u8 = undefined;
    for (payload[0..2048], 0..) |*byte, index| byte.* = @intCast(index & 15);
    for (payload[2048..], 0..) |*byte, index| byte.* = @intCast(224 + (index & 15));
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = payload.len }};
    const lengths = [_]u32{ 2048, 2048 };
    const types = [_]u8{ 0, 1 };
    const block_plan: block_split_plan.Plan = .{
        .lengths = @constCast(&lengths),
        .types = @constCast(&types),
        .type_count = 2,
        .estimated_bits = 0,
    };
    const plan = (try chooseAlloc(std.testing.allocator, &payload, &commands, block_plan, .{})) orelse
        return error.TestUnexpectedResult;
    defer plan.deinit(std.testing.allocator);
    try plan.validate(payload.len);
    try std.testing.expect(plan.tree_count >= 2);
    try std.testing.expectEqual(@as(usize, 128), plan.context_map.len);
}

test "joint literal clustering is deterministic and cleans allocation failures" {
    var payload: [4096]u8 = undefined;
    for (&payload, 0..) |*byte, index| byte.* = @intCast((index * 37) & 255);
    const commands = [_]command_plan.Command{.{ .insert_start = 0, .insert_len = payload.len }};
    const lengths = [_]u32{ 1024, 2048, 1024 };
    const types = [_]u8{ 0, 1, 0 };
    const block_plan: block_split_plan.Plan = .{
        .lengths = @constCast(&lengths),
        .types = @constCast(&types),
        .type_count = 2,
        .estimated_bits = 0,
    };
    const first = (try chooseAlloc(std.testing.allocator, &payload, &commands, block_plan, .{})) orelse
        return error.TestUnexpectedResult;
    defer first.deinit(std.testing.allocator);
    const second = (try chooseAlloc(std.testing.allocator, &payload, &commands, block_plan, .{})) orelse
        return error.TestUnexpectedResult;
    defer second.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u2, first.context_modes, second.context_modes);
    try std.testing.expectEqualSlices(u8, first.context_map, second.context_map);
    try std.testing.expectEqual(first.tree_count, second.tree_count);

    const Test = struct {
        fn run(allocator: std.mem.Allocator, input: []const u8, stream: []const command_plan.Command, plan: block_split_plan.Plan) !void {
            const candidate = try chooseAlloc(allocator, input, stream, plan, .{});
            if (candidate) |owned| owned.deinit(allocator);
        }
    };
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        Test.run,
        .{ payload[0..], commands[0..], block_plan },
    );
}

test {
    _ = @import("joint_context/model_tests.zig");
}
