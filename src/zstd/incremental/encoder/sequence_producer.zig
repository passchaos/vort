//! A block's producer output survives recoverable wire and checksum refusals.
const std = @import("std");
const external = @import("../../encode/external_sequence.zig");
const Sequence = external.Sequence;
pub const Input = external.BlockInput;

pub const Producer = struct {
    context: ?*anyopaque = null,
    /// Fill the first returned count of sequences. Null declines this block.
    /// All supplied slices are borrowed only for this call.
    produce: *const fn (?*anyopaque, Input, []Sequence) ?usize,
    fallback_on_failure: bool = false,
};

pub const Binding = struct {
    const Plan = struct {
        last: bool,
        selection: union(enum) { builtin, invalid, sequences: usize },
    };

    registration: ?Producer = null,
    sequences: std.ArrayList(Sequence) = .empty,
    plan: ?Plan = null,

    pub fn deinit(self: *Binding, allocator: std.mem.Allocator) void {
        self.sequences.deinit(allocator);
    }

    pub fn resetBlock(self: *Binding) void {
        self.plan = null;
    }

    pub fn retainedBytes(self: Binding) error{IntegerOverflow}!usize {
        return std.math.mul(usize, self.sequences.capacity, @sizeOf(Sequence)) catch error.IntegerOverflow;
    }

    pub fn needsBuiltinHistoryIndex(self: Binding) bool {
        return if (self.registration) |producer| producer.fallback_on_failure else true;
    }

    pub fn hasPreparedNonFinal(self: Binding) bool {
        return if (self.plan) |plan| !plan.last else false;
    }

    pub fn prepare(self: *Binding, allocator: std.mem.Allocator, input: Input) (std.mem.Allocator.Error || error{InvalidBlockPlan})!?[]const Sequence {
        const producer = self.registration orelse return null;
        if (input.block.len == 0) return null;
        if (self.plan == null) {
            // A match spans at least three bytes, with one extra slot for the
            // optional final literal record.
            const capacity = input.block.len / 3 + 1;
            try self.sequences.ensureTotalCapacityPrecise(allocator, capacity);
            const buffer = self.sequences.allocatedSlice()[0..capacity];
            // Initialize the workspace so an underfilled result is validated
            // as an invalid sequence list rather than reading undefined data.
            @memset(buffer, .{ .literal_len = std.math.maxInt(usize) });
            self.plan = .{
                .last = input.last,
                .selection = if (producer.produce(producer.context, input, buffer)) |produced|
                    (if (produced <= buffer.len) .{ .sequences = produced } else .invalid)
                else if (producer.fallback_on_failure) .builtin else .invalid,
            };
        }
        const plan = self.plan.?;
        std.debug.assert(plan.last == input.last);
        return switch (plan.selection) {
            .builtin => null,
            .invalid => error.InvalidBlockPlan,
            .sequences => |len| self.sequences.allocatedSlice()[0..len],
        };
    }
};
