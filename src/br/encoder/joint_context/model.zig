//! A winning literal model borrowed by one immutable input/command/plan group.
//! The key tracks storage identity and shape, not contents or Plan addresses.
const std = @import("std");
const command_plan = @import("../command_plan.zig");
const literal_plan = @import("../literal_entropy_plan.zig");
const dynamic_context_map = @import("../dynamic_context_map.zig");

pub const Alphabet = command_plan.PrefixAlphabetFor(256);
pub const max_input: usize = 64 * 1024;
pub const max_types: usize = 16;
pub const max_trees: usize = 64;
pub const max_requested_bytes: usize = 128 * 1024;
pub const Error = error{ InvalidOptions, IntegerOverflow };

const Key = struct {
    input: []const u8,
    commands: []const command_plan.Command,
    block_lengths: []const u32,
    block_types: []const u8,
    context_modes: []const u2,
    context_map: []const u8,
    type_count: u16,
    tree_count: u16,
    estimated_bits: u64,

    fn init(input: []const u8, commands: []const command_plan.Command, plan: *const literal_plan.Plan) Key {
        return .{
            .input = input,
            .commands = commands,
            .block_lengths = plan.block_plan.lengths,
            .block_types = plan.block_plan.types,
            .context_modes = plan.context_modes,
            .context_map = plan.context_map,
            .type_count = plan.block_plan.type_count,
            .tree_count = plan.tree_count,
            .estimated_bits = plan.block_plan.estimated_bits,
        };
    }

    fn matches(self: Key, other: Key) bool {
        return sameSlice(u8, self.input, other.input) and
            sameSlice(command_plan.Command, self.commands, other.commands) and
            sameSlice(u32, self.block_lengths, other.block_lengths) and
            sameSlice(u8, self.block_types, other.block_types) and
            sameSlice(u2, self.context_modes, other.context_modes) and
            sameSlice(u8, self.context_map, other.context_map) and
            self.type_count == other.type_count and self.tree_count == other.tree_count and
            self.estimated_bits == other.estimated_bits;
    }
};

fn sameSlice(comptime T: type, a: []const T, b: []const T) bool {
    return a.ptr == b.ptr and a.len == b.len;
}

/// Exact requested heap storage, including the Model descriptor and the full
/// backing capacities, even when fewer trees are active. Caller input, commands,
/// plan storage, allocator overhead and the planner's transient work are excluded.
pub fn storageRequestedBytes(alphabet_capacity: usize, length_capacity: usize, map_tokens: usize) error{IntegerOverflow}!usize {
    var bytes: usize = @sizeOf(Model);
    for ([_]usize{ alphabet_capacity, length_capacity, map_tokens }, [_]usize{ @sizeOf(Alphabet), @sizeOf([256]u4), @sizeOf(dynamic_context_map.Token) }) |count, size| {
        const allocation = std.math.mul(usize, count, size) catch return error.IntegerOverflow;
        bytes = std.math.add(usize, bytes, allocation) catch return error.IntegerOverflow;
    }
    return bytes;
}

pub const Model = struct {
    key: Key,
    alphabets: []Alphabet,
    lengths: [][256]u4,
    tree_count: usize,
    literal_count: usize,
    literal_payload_bits: u64,
    context_map: dynamic_context_map.Plan,

    /// Transfers arrays and map tokens only on success. They must already be the
    /// exact model of the validated plan; no histogram or map is rebuilt here.
    pub fn initOwned(
        allocator: std.mem.Allocator,
        input: []const u8,
        commands: []const command_plan.Command,
        plan: *const literal_plan.Plan,
        alphabets: []Alphabet,
        lengths: [][256]u4,
        literal_count: usize,
        literal_payload_bits: u64,
        context_map: dynamic_context_map.Plan,
    ) (std.mem.Allocator.Error || Error)!*Model {
        const bytes = try storageRequestedBytes(alphabets.len, lengths.len, context_map.tokens.len);
        if (bytes > max_requested_bytes or input.len > max_input or
            plan.block_plan.type_count == 0 or plan.block_plan.type_count > max_types or
            plan.tree_count < 2 or plan.tree_count > alphabets.len or
            alphabets.len != lengths.len or alphabets.len > max_trees or
            context_map.tree_count != plan.tree_count or context_map.map_len != plan.context_map.len or
            context_map.tokens.len > context_map.map_len)
            return error.InvalidOptions;
        const result = try allocator.create(Model);
        result.* = .{
            .key = Key.init(input, commands, plan),
            .alphabets = alphabets,
            .lengths = lengths,
            .tree_count = plan.tree_count,
            .literal_count = literal_count,
            .literal_payload_bits = literal_payload_bits,
            .context_map = context_map,
        };
        return result;
    }

    pub fn alphabetSlice(self: *const Model) []const Alphabet {
        return self.alphabets[0..self.tree_count];
    }

    pub fn lengthSlice(self: *const Model) []const [256]u4 {
        return self.lengths[0..self.tree_count];
    }

    pub fn requestedBytes(self: *const Model) error{IntegerOverflow}!usize {
        return storageRequestedBytes(self.alphabets.len, self.lengths.len, self.context_map.tokens.len);
    }

    /// Caller storage must remain alive and immutable until deinit. A copied or
    /// moved Plan descriptor remains a match while every borrowed slice agrees.
    pub fn matches(self: *const Model, input: []const u8, commands: []const command_plan.Command, plan: *const literal_plan.Plan) bool {
        return self.key.matches(Key.init(input, commands, plan));
    }

    pub fn deinit(self: *Model, allocator: std.mem.Allocator) void {
        allocator.free(self.alphabets);
        allocator.free(self.lengths);
        self.context_map.deinit(allocator);
        allocator.destroy(self);
    }
};
