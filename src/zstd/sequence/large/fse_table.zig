const std = @import("std");
const builtin = @import("builtin");
const fse_entry = @import("../fse_entry.zig");

pub const text_section = switch (builtin.object_format) {
    .elf => ".vort_zstd_fse_256",
    .macho => "__TEXT,__vort_zstd_f256",
    .coff => ".text$vort_zstd_fse_256",
    else => ".text",
};

pub const Error = error{CorruptFrame};
const max_sequence_symbol_count = 53;

/// Build a 256-state mapped FSE table after the wire parser has verified the
/// normalized-count sum and established that no `-1` probability is present.
/// Symbols are expanded into a byte spread buffer and placed in two steps per
/// iteration, then one ascending state pass writes the final mapped entries.
/// This mirrors libzstd's table layout work without materializing an
/// intermediate mapped-entry table.
pub noinline fn buildNoLowProbability(
    values: []const u16,
    entries: anytype,
    bases: []const usize,
    additional_bits: []const u8,
) linksection(text_section) Error!void {
    if (entries.len != 256 or values.len > max_sequence_symbol_count or values.len > bases.len or values.len > additional_bits.len)
        return error.CorruptFrame;

    const table_size: usize = 256;
    var normalized_total: usize = 0;
    for (values) |value| {
        if (value == 0) return error.CorruptFrame;
        const probability: usize = value - 1;
        if (probability > table_size - normalized_total) return error.CorruptFrame;
        normalized_total += probability;
    }
    if (normalized_total != table_size) return error.CorruptFrame;

    buildNoLowProbabilityAssumeValid(values, entries, bases, additional_bits);
}

/// Build the same table when the normalized-count parser has already proved
/// the 256-state sum and the caller has established that no value is zero.
pub noinline fn buildNoLowProbabilityAssumeValid(
    values: []const u16,
    entries: anytype,
    bases: []const usize,
    additional_bits: []const u8,
) void {
    std.debug.assert(entries.len == 256);
    std.debug.assert(values.len <= max_sequence_symbol_count);
    std.debug.assert(values.len <= bases.len);
    std.debug.assert(values.len <= additional_bits.len);

    const table_size: usize = 256;
    const spread_step = (table_size >> 1) + (table_size >> 3) + 3;
    var spread: [table_size + 8]u8 = undefined;
    var spread_len: usize = 0;
    var symbol_next: [max_sequence_symbol_count]u16 = undefined;
    var templates: [max_sequence_symbol_count]u64 = undefined;
    for (values, 0..) |value, symbol| {
        if (value > 1) {
            const probability = value - 1;
            symbol_next[symbol] = @intCast(probability);
            templates[symbol] = fse_entry.entryTemplate(@intCast(bases[symbol]), additional_bits[symbol]);
            const repeated: u64 = 0x0101_0101_0101_0101 * @as(u64, @intCast(symbol));
            var offset: usize = 0;
            while (offset < probability) : (offset += 8) {
                const destination: *align(1) u64 = @ptrCast(&spread[spread_len + offset]);
                destination.* = repeated;
            }
            spread_len += probability;
        } else {
            symbol_next[symbol] = 0;
        }
    }
    std.debug.assert(spread_len == table_size);

    var symbols: [table_size]u8 = undefined;
    var position: usize = 0;
    var index: usize = 0;
    while (index < table_size) : (index += 2) {
        symbols[position] = spread[index];
        position = (position + spread_step) & (table_size - 1);
        symbols[position] = spread[index + 1];
        position = (position + spread_step) & (table_size - 1);
    }
    std.debug.assert(position == 0);

    const transitions = fse_entry.transitionRow(8);
    for (entries, symbols) |*entry, symbol| {
        const next_state = symbol_next[symbol];
        symbol_next[symbol] += 1;
        fse_entry.storeEntryTemplate(entry, templates[symbol], transitions[@intCast(next_state)]);
    }
}
