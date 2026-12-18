const std = @import("std");
const builtin = @import("builtin");

/// Precomputed transition words for every next-state value. Bits 0..15 hold
/// `(next_state << state_bits) - table_size`, bits 24..31 hold `state_bits`.
/// The index is the unshifted next-state counter, which can reach
/// `2 * table_size - 1` for a symbol holding more than half the probability
/// mass.
const transition_rows: [5][1024]u32 = .{
    makeTransitionRow(5),
    makeTransitionRow(6),
    makeTransitionRow(7),
    makeTransitionRow(8),
    makeTransitionRow(9),
};

fn makeTransitionRow(comptime accuracy_log: u4) [1024]u32 {
    @setEvalBranchQuota(20000);
    const table_size = @as(usize, 1) << accuracy_log;
    var row: [1024]u32 = @splat(0);
    for (1..table_size * 2) |next_state| {
        const log2_next = std.math.log2_int(usize, next_state);
        const state_bits: u8 = @intCast(@as(u4, accuracy_log) - @as(u4, @intCast(log2_next)));
        const next_entry = (next_state << @intCast(state_bits)) - table_size;
        row[next_state] = @as(u32, @intCast(next_entry)) | (@as(u32, state_bits) << 24);
    }
    return row;
}

pub fn transitionRow(accuracy_log: u8) *const [1024]u32 {
    std.debug.assert(accuracy_log >= 5 and accuracy_log <= 9);
    return &transition_rows[accuracy_log - 5];
}

fn canPackEntry(comptime Entry: type) bool {
    if (@sizeOf(Entry) != 8) return false;
    if (@offsetOf(Entry, "base") != 0 or @sizeOf(@FieldType(Entry, "base")) != 4) return false;
    if (@offsetOf(Entry, "next_state") != 4 or @sizeOf(@FieldType(Entry, "next_state")) != 2) return false;
    if (@offsetOf(Entry, "additional_bits") != 6 or @sizeOf(@FieldType(Entry, "additional_bits")) != 1) return false;
    if (@offsetOf(Entry, "state_bits") != 7 or @sizeOf(@FieldType(Entry, "state_bits")) != 1) return false;
    return builtin.cpu.arch.endian() == .little;
}

/// Pack the symbol-invariant entry fields into their final bit positions.
pub inline fn entryTemplate(base: u32, additional_bits: u8) u64 {
    return @as(u64, base) | (@as(u64, additional_bits) << 48);
}

/// Write one mapped FSE entry from a precomputed template and transition word.
pub inline fn storeEntryTemplate(
    entry: anytype,
    template: u64,
    transition: u32,
) void {
    const Entry = @TypeOf(entry.*);
    if (comptime canPackEntry(Entry)) {
        const word: u64 = template | (@as(u64, transition) << 32);
        @as(*align(1) u64, @ptrFromInt(@intFromPtr(entry))).* = word;
    } else {
        entry.* = .{
            .base = @truncate(template),
            .additional_bits = @truncate(template >> 48),
            .next_state = @intCast(transition & 0xffff),
            .state_bits = @intCast(transition >> 24),
        };
    }
}

/// Write one mapped FSE entry from a precomputed transition word. When the
/// caller's entry type has the sequence-symbol layout, the four fields become
/// one 64-bit store instead of four narrow stores.
pub inline fn storeEntry(
    entry: anytype,
    base: u32,
    additional_bits: u8,
    transition: u32,
) void {
    storeEntryTemplate(entry, entryTemplate(base, additional_bits), transition);
}

test "Zstd FSE transition row matches scalar state math" {
    inline for (5..10) |accuracy_log| {
        const table_size = @as(usize, 1) << accuracy_log;
        const row = transitionRow(@intCast(accuracy_log));
        for (1..table_size * 2) |next_state| {
            const bits: u8 = @intCast(accuracy_log - std.math.log2_int(usize, next_state));
            const expected_entry = (next_state << @intCast(bits)) - table_size;
            const packed_transition = row[next_state];
            try std.testing.expectEqual(@as(u16, @intCast(expected_entry)), @as(u16, @truncate(packed_transition)));
            try std.testing.expectEqual(bits, @as(u8, @intCast(packed_transition >> 24)));
        }
    }
}

test "Zstd FSE packed entry store matches struct assignment" {
    const Entry = struct {
        base: u32,
        additional_bits: u8,
        next_state: u16,
        state_bits: u8,
    };
    var packed_entry: Entry = undefined;
    var scalar_entry: Entry = undefined;
    const row = transitionRow(8);
    for (1..512) |next_state| {
        const transition = row[next_state];
        storeEntry(&packed_entry, 37, 5, transition);
        scalar_entry = .{
            .base = 37,
            .additional_bits = 5,
            .next_state = @intCast(transition & 0xffff),
            .state_bits = @intCast(transition >> 24),
        };
        try std.testing.expectEqual(scalar_entry, packed_entry);
    }
}
