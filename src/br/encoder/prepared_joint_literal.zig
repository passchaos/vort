//! Exact preparation of a joint temporal/context literal candidate.
//! Plans, input and commands remain immutable borrows until this owner dies.
const std = @import("std");
const command_plan = @import("command_plan.zig");
const command_encoding = @import("command_encoding.zig");
const common_plan = @import("prepared_command_distance.zig");
const compound_wire = @import("compound_wire.zig");
const distance = @import("distance.zig");
const literal_context = @import("literal_context.zig");
const literal_plan = @import("literal_entropy_plan.zig");
const retained_model = @import("joint_context/model.zig");
const block_code = @import("adaptive_block_code.zig");
const context_map = @import("dynamic_context_map.zig");
const counting = @import("counting_writer.zig");
const weighted = @import("weighted_payload.zig");
const huffman = @import("../../huffman.zig");
const BitCount = @import("../../io/bit_count.zig").BitCount;

pub const max_types = 16;
pub const max_trees = 64;
pub const max_input = 64 * 1024;
pub const Alphabet = command_plan.PrefixAlphabetFor(256);

const Key = struct {
    common: common_plan.Key,
    input_ptr: [*]const u8,
    input_len: usize,
    joint_ptr: *const literal_plan.Plan,
    lengths_ptr: [*]u32,
    types_ptr: [*]u8,
    modes_ptr: [*]u2,
    map_ptr: [*]u8,
    blocks: usize,
    types: u16,
    trees: u16,
    initial_previous: [2]u8,

    fn init(input: []const u8, commands: []const command_plan.Command, options: anytype) Key {
        const joint = options.literal_entropy_plan.?;
        return .{ .common = common_plan.Key.init(options, commands), .input_ptr = input.ptr, .input_len = input.len, .joint_ptr = joint, .lengths_ptr = joint.block_plan.lengths.ptr, .types_ptr = joint.block_plan.types.ptr, .modes_ptr = joint.context_modes.ptr, .map_ptr = joint.context_map.ptr, .blocks = joint.block_plan.blockCount(), .types = joint.block_plan.type_count, .trees = joint.tree_count, .initial_previous = options.initial_previous };
    }

    fn matches(self: Key, input: []const u8, commands: []const command_plan.Command, options: anytype) bool {
        const joint = options.literal_entropy_plan orelse return false;
        return self.common.matches(options, commands) and self.input_ptr == input.ptr and self.input_len == input.len and
            self.joint_ptr == joint and self.lengths_ptr == joint.block_plan.lengths.ptr and self.types_ptr == joint.block_plan.types.ptr and
            self.modes_ptr == joint.context_modes.ptr and self.map_ptr == joint.context_map.ptr and self.blocks == joint.block_plan.blockCount() and
            self.blocks == joint.block_plan.types.len and self.types == joint.context_modes.len and
            joint.context_map.len == @as(usize, self.types) * 64 and self.types == joint.block_plan.type_count and
            self.trees == joint.tree_count and std.mem.eql(u8, &self.initial_previous, &options.initial_previous);
    }
};

pub const Prepared = struct {
    key: Key,
    common: common_plan.Prepared,
    borrowed_common: ?*const common_plan.Prepared = null,
    borrowed_model: ?*const retained_model.Model = null,
    alphabets: []const Alphabet,
    lengths: []const [256]u4,
    split_code: block_code.Code,
    context_map: context_map.Plan,
    literal_count: usize,
    header_bits: BitCount,
    payload_bits: BitCount,
    wire_len: usize,

    pub fn init(comptime S: type, allocator: std.mem.Allocator, input: []const u8, commands: []const command_plan.Command, options: S.Options) !*Prepared {
        if (!S.supported(input, commands, options)) return error.InvalidBlockPlan;
        const joint = options.literal_entropy_plan.?;
        var literal_count: usize = 0;
        var produced: usize = 0;
        for (commands) |command| {
            if (command.insert_start != produced or command.insert_len > input.len - produced) return error.InvalidBlockPlan;
            literal_count += command.insert_len;
            produced += command.insert_len;
            if (command.outputLen() > input.len - produced) return error.InvalidBlockPlan;
            produced += command.outputLen();
        }
        if (produced != input.len) return error.InvalidBlockPlan;
        try joint.validate(literal_count);
        const frequencies = try allocator.alloc([256]u32, joint.tree_count);
        defer allocator.free(frequencies);
        @memset(frequencies, @splat(0));
        const alphabets = try allocator.alloc(Alphabet, joint.tree_count);
        errdefer allocator.free(alphabets);
        const lengths = try allocator.alloc([256]u4, joint.tree_count);
        errdefer allocator.free(lengths);
        const result = try allocator.create(Prepared);
        errdefer allocator.destroy(result);
        result.borrowed_common = null;
        result.borrowed_model = null;
        result.common = common_plan.Prepared.init(options, commands);
        var command_frequencies: [common_plan.command_capacity]u32 = undefined;
        var command_alphabet: command_plan.PrefixAlphabet = undefined;
        command_alphabet.len = 0;
        var command_seen: command_plan.PrefixAlphabet.Seen = @splat(0);
        var command_symbols: [common_plan.symbol_capacity]u16 = undefined;
        var distance_frequencies: [common_plan.distance_capacity]u32 = @splat(0);
        var repeats = options.starting_last_distances;
        var extras: BitCount = 0;
        var index: usize = 0;
        var block: usize = 0;
        var end: usize = joint.block_plan.lengths[0];
        for (commands, 0..) |command, command_index| {
            const physical = if (command.has_copy) try S.wireDistance(command, options.window_bits, options.compound_dictionary_size, options.initial_output_pos) else 0;
            const recent = if (options.use_recent_distances and command.has_copy and compound_wire.canUseRecentDistance(command.source)) S.recentDistance(physical, &repeats) else null;
            const encoded = command_encoding.forLengths(command.insert_len, command.copy_len, recent == 0) orelse command_encoding.forLengths(command.insert_len, command.copy_len, false) orelse return error.InvalidBlockPlan;
            try command_alphabet.recordFrequencySeen(&command_frequencies, &command_seen, encoded.symbol);
            if (commands.len <= command_symbols.len) command_symbols[command_index] = encoded.symbol;
            extras = try weighted.add(extras, @as(BitCount, encoded.command.insert_extra_bits) + encoded.command.copy_extra_bits);
            for (input[command.insert_start..][0..command.insert_len], command.insert_start..) |literal, position| {
                if (index == end) {
                    block += 1;
                    end += joint.block_plan.lengths[block];
                }
                const tree = treeFor(input, position, joint, joint.block_plan.types[block], options.initial_previous);
                frequencies[tree][literal] += 1;
                index += 1;
            }
            if (command.has_copy and encoded.command.distance_code == -1) {
                const value = if (recent) |symbol| distance.Encoding{ .symbol = symbol } else distance.encodeWithFormat(physical, options.distance_parameters, .standard) orelse return error.InvalidBlockPlan;
                if (value.symbol >= common_plan.distance_capacity) return error.InvalidBlockPlan;
                distance_frequencies[value.symbol] += 1;
                extras = try weighted.add(extras, value.extra_bits);
            }
            if (command.has_copy and compound_wire.updatesRecentDistance(command.source, recent == 0)) S.pushDistance(&repeats, physical);
        }
        if (for (distance_frequencies) |frequency| {
            if (frequency != 0) break false;
        } else true) distance_frequencies[0] = 1;
        try command_alphabet.sortByFrequencies(&command_frequencies);
        const command_lengths = if (command_alphabet.len <= 4) @as([common_plan.command_capacity]u4, @splat(0)) else try command_alphabet.codeLengths(&command_frequencies);
        var distance_alphabet: command_plan.PrefixAlphabetFor(common_plan.distance_capacity) = undefined;
        try command_plan.alphabetFromFrequenciesInto(common_plan.distance_capacity, &distance_alphabet, &distance_frequencies);
        const distance_lengths = if (distance_alphabet.len <= 4) @as([common_plan.distance_capacity]u4, @splat(0)) else try distance_alphabet.codeLengths(&distance_frequencies);
        try result.common.captureCounted(&command_frequencies, &command_alphabet, &command_lengths, &distance_frequencies, &distance_alphabet, &distance_lengths, extras, if (commands.len <= command_symbols.len) &command_symbols else null);
        for (frequencies, alphabets, lengths) |*frequency, *alphabet, *tree_lengths| {
            if (for (frequency) |count| {
                if (count != 0) break false;
            } else true) frequency[0] = 1;
            try command_plan.alphabetFromFrequenciesInto(256, alphabet, frequency);
            tree_lengths.* = try alphabet.codeLengths(frequency);
        }
        var code = try block_code.Code.init(allocator, &joint.block_plan, literal_count);
        errdefer code.deinit(allocator);
        const map = try context_map.choose(allocator, joint.context_map, joint.tree_count);
        errdefer map.deinit(allocator);
        result.key = Key.init(input, commands, options);
        result.alphabets = alphabets;
        result.lengths = lengths;
        result.split_code = code;
        result.context_map = map;
        result.literal_count = literal_count;
        var header = counting.Writer.init(0);
        try S.header(allocator, &header, input, options, result);
        result.header_bits = try header.checkedBitPosition();
        var payload = try weighted.histogram(common_plan.command_capacity, &result.common.command_frequencies, &result.common.command_alphabet, &result.common.command_lengths, true);
        payload = try weighted.add(payload, try weighted.histogram(common_plan.distance_capacity, &distance_frequencies, &distance_alphabet, &distance_lengths, true));
        payload = try weighted.add(payload, extras);
        for (frequencies, alphabets, lengths) |*frequency, *alphabet, *tree_lengths|
            payload = try weighted.add(payload, try weighted.histogram(256, frequency, alphabet, tree_lengths, false));
        var switches = counting.Writer.init(0);
        for (1..joint.block_plan.blockCount()) |i| try code.writeSwitch(allocator, &switches, i);
        result.payload_bits = try weighted.add(payload, try switches.checkedBitPosition());
        result.wire_len = try weighted.ceilBytes(try weighted.add(result.header_bits, result.payload_bits));
        return result;
    }

    pub fn commonPlan(self: *const Prepared) *const common_plan.Prepared {
        return self.borrowed_common orelse &self.common;
    }

    /// Model and optional common state remain immutable borrows until deinit.
    /// Literal histograms, Huffman lengths and map planning are already complete.
    pub fn initFromModel(comptime S: type, allocator: std.mem.Allocator, input: []const u8, commands: []const command_plan.Command, options: S.Options, model: *const retained_model.Model, shared_common: ?*const common_plan.Prepared) !*Prepared {
        if (!S.supported(input, commands, options)) return error.InvalidBlockPlan;
        const joint = options.literal_entropy_plan.?;
        if (!model.matches(input, commands, joint)) return error.InvalidBlockPlan;
        if (shared_common) |common| {
            if (!common.ready or common.has_exact_commands or !common.key.matches(options, commands))
                return error.InvalidBlockPlan;
        }
        var literal_count: usize = 0;
        var produced: usize = 0;
        for (commands) |command| {
            if (command.insert_start != produced or command.insert_len > input.len - produced) return error.InvalidBlockPlan;
            literal_count += command.insert_len;
            produced += command.insert_len;
            if (command.outputLen() > input.len - produced) return error.InvalidBlockPlan;
            produced += command.outputLen();
        }
        if (produced != input.len or literal_count != model.literal_count) return error.InvalidBlockPlan;
        try joint.validate(literal_count);
        const result = try allocator.create(Prepared);
        errdefer allocator.destroy(result);
        var code = try block_code.Code.init(allocator, &joint.block_plan, literal_count);
        errdefer code.deinit(allocator);
        result.* = .{
            .key = Key.init(input, commands, options),
            .common = undefined,
            .borrowed_common = shared_common,
            .borrowed_model = model,
            .alphabets = model.alphabetSlice(),
            .lengths = model.lengthSlice(),
            .split_code = code,
            .context_map = model.context_map,
            .literal_count = literal_count,
            .header_bits = 0,
            .payload_bits = 0,
            .wire_len = 0,
        };
        if (shared_common == null) try prepareCommon(S, commands, options, &result.common);
        const common = result.commonPlan();
        var header = counting.Writer.init(0);
        try S.header(allocator, &header, input, options, result);
        result.header_bits = try header.checkedBitPosition();
        var payload = try weighted.histogram(common_plan.command_capacity, &common.command_frequencies, &common.command_alphabet, &common.command_lengths, true);
        payload = try weighted.add(payload, try weighted.histogram(common_plan.distance_capacity, &common.distance_frequencies, &common.distance_alphabet, &common.distance_lengths, true));
        payload = try weighted.add(payload, common.payload_extra_bits);
        payload = try weighted.add(payload, model.literal_payload_bits);
        var switches = counting.Writer.init(0);
        for (1..joint.block_plan.blockCount()) |i| try code.writeSwitch(allocator, &switches, i);
        result.payload_bits = try weighted.add(payload, try switches.checkedBitPosition());
        result.wire_len = try weighted.ceilBytes(try weighted.add(result.header_bits, result.payload_bits));
        return result;
    }

    pub fn deinit(self: *Prepared, allocator: std.mem.Allocator) void {
        if (self.borrowed_model == null) {
            allocator.free(self.alphabets);
            allocator.free(self.lengths);
            self.context_map.deinit(allocator);
        }
        self.split_code.deinit(allocator);
        allocator.destroy(self);
    }
};

/// Cold command/distance preparation for a retained literal model. Its literal
/// evidence is independent, so no literal walk or tree rebuild belongs here.
fn prepareCommon(comptime S: type, commands: []const command_plan.Command, options: S.Options, result: *common_plan.Prepared) !void {
    result.* = common_plan.Prepared.init(options, commands);
    var command_frequencies: [common_plan.command_capacity]u32 = undefined;
    var command_alphabet: command_plan.PrefixAlphabet = undefined;
    command_alphabet.len = 0;
    var seen: command_plan.PrefixAlphabet.Seen = @splat(0);
    var symbols: [common_plan.symbol_capacity]u16 = undefined;
    var distance_frequencies: [common_plan.distance_capacity]u32 = @splat(0);
    var repeats = options.starting_last_distances;
    var extras: BitCount = 0;
    for (commands, 0..) |command, index| {
        const physical = if (command.has_copy) try S.wireDistance(command, options.window_bits, options.compound_dictionary_size, options.initial_output_pos) else 0;
        const recent = if (options.use_recent_distances and command.has_copy and compound_wire.canUseRecentDistance(command.source)) S.recentDistance(physical, &repeats) else null;
        const encoded = command_encoding.forLengths(command.insert_len, command.copy_len, recent == 0) orelse command_encoding.forLengths(command.insert_len, command.copy_len, false) orelse return error.InvalidBlockPlan;
        try command_alphabet.recordFrequencySeen(&command_frequencies, &seen, encoded.symbol);
        if (commands.len <= symbols.len) symbols[index] = encoded.symbol;
        extras = try weighted.add(extras, @as(BitCount, encoded.command.insert_extra_bits) + encoded.command.copy_extra_bits);
        if (command.has_copy and encoded.command.distance_code == -1) {
            const value = if (recent) |symbol| distance.Encoding{ .symbol = symbol } else distance.encodeWithFormat(physical, options.distance_parameters, .standard) orelse return error.InvalidBlockPlan;
            if (value.symbol >= common_plan.distance_capacity) return error.InvalidBlockPlan;
            distance_frequencies[value.symbol] += 1;
            extras = try weighted.add(extras, value.extra_bits);
        }
        if (command.has_copy and compound_wire.updatesRecentDistance(command.source, recent == 0)) S.pushDistance(&repeats, physical);
    }
    if (for (distance_frequencies) |frequency| {
        if (frequency != 0) break false;
    } else true) distance_frequencies[0] = 1;
    try command_alphabet.sortByFrequencies(&command_frequencies);
    const command_lengths = if (command_alphabet.len <= 4) @as([common_plan.command_capacity]u4, @splat(0)) else try command_alphabet.codeLengths(&command_frequencies);
    var distance_alphabet: command_plan.PrefixAlphabetFor(common_plan.distance_capacity) = undefined;
    try command_plan.alphabetFromFrequenciesInto(common_plan.distance_capacity, &distance_alphabet, &distance_frequencies);
    const distance_lengths = if (distance_alphabet.len <= 4) @as([common_plan.distance_capacity]u4, @splat(0)) else try distance_alphabet.codeLengths(&distance_frequencies);
    try result.captureCounted(&command_frequencies, &command_alphabet, &command_lengths, &distance_frequencies, &distance_alphabet, &distance_lengths, extras, if (commands.len <= symbols.len) &symbols else null);
}

fn treeFor(input: []const u8, position: usize, joint: *const literal_plan.Plan, block_type: usize, initial: [2]u8) u8 {
    const previous = if (position == 0) initial[1] else input[position - 1];
    const second = if (position == 0) initial[0] else if (position == 1) initial[1] else input[position - 2];
    const context = literal_context.valueClustered(joint.context_modes[block_type], previous, second);
    return joint.context_map[block_type * 64 + context];
}

pub fn write(comptime S: type, allocator: std.mem.Allocator, writer: anytype, input: []const u8, commands: []const command_plan.Command, options: S.Options, prepared: *const Prepared) !void {
    if (!S.supported(input, commands, options) or !prepared.key.matches(input, commands, options) or !prepared.commonPlan().ready) return error.InvalidBlockPlan;
    const joint = options.literal_entropy_plan.?;
    if (prepared.borrowed_model) |model| if (!model.matches(input, commands, joint)) return error.InvalidBlockPlan;
    if (prepared.borrowed_common) |common| {
        if (common.has_exact_commands or !common.key.matches(options, commands)) return error.InvalidBlockPlan;
    }
    const common = prepared.commonPlan();
    const encoders = try allocator.alloc(huffman.HuffmanTable(256).Encoder, joint.tree_count);
    defer allocator.free(encoders);
    for (encoders, prepared.alphabets, prepared.lengths) |*encoder, *alphabet, *lengths| encoder.* = try S.literalEncoder(lengths, alphabet);
    try S.header(allocator, writer, input, options, prepared);
    var repeats = options.starting_last_distances;
    var index: usize = 0;
    var block: usize = 0;
    var end: usize = joint.block_plan.lengths[0];
    for (commands, 0..) |command, command_index| {
        const physical = if (command.has_copy) try S.wireDistance(command, options.window_bits, options.compound_dictionary_size, options.initial_output_pos) else 0;
        const recent = if (options.use_recent_distances and command.has_copy and compound_wire.canUseRecentDistance(command.source)) S.recentDistance(physical, &repeats) else null;
        const encoded = try S.commandEncoding(common, command_index, commands.len, command, recent);
        if (common.command_alphabet.len > 1) {
            if (common.command_alphabet.len <= 4) {
                const code = common.command_alphabet.simpleCode(encoded.symbol).?;
                try writer.writeHuffmanBits(allocator, code.code, code.bits);
            } else try writer.writeHuffmanBits(allocator, common.command_encoder.codes[encoded.symbol], common.command_encoder.bits[encoded.symbol]);
        }
        try S.writeExtras(allocator, writer, encoded, command.insert_len, command.copy_len);
        for (input[command.insert_start..][0..command.insert_len], command.insert_start..) |literal, position| {
            if (index == end) {
                block += 1;
                try prepared.split_code.writeSwitch(allocator, writer, block);
                end += joint.block_plan.lengths[block];
            }
            const tree = treeFor(input, position, joint, joint.block_plan.types[block], options.initial_previous);
            const encoder = &encoders[tree];
            if (encoder.bits[literal] != 0) try writer.writeHuffmanBits(allocator, encoder.codes[literal], encoder.bits[literal]);
            index += 1;
        }
        if (command.has_copy and encoded.command.distance_code == -1) {
            const value = if (recent) |symbol| distance.Encoding{ .symbol = symbol } else distance.encodeWithFormat(physical, options.distance_parameters, .standard) orelse return error.InvalidBlockPlan;
            if (common.distance_alphabet.len > 1) {
                if (common.distance_alphabet.len <= 4) {
                    const code = common.distance_alphabet.simpleCode(value.symbol).?;
                    try writer.writeHuffmanBits(allocator, code.code, code.bits);
                } else try writer.writeHuffmanBits(allocator, common.distance_encoder.codes[value.symbol], common.distance_encoder.bits[value.symbol]);
            }
            if (value.extra_bits != 0) try writer.writeBits(allocator, value.extra, value.extra_bits);
        }
        if (command.has_copy and compound_wire.updatesRecentDistance(command.source, recent == 0)) S.pushDistance(&repeats, physical);
    }
    if (index != prepared.literal_count or block + 1 != joint.block_plan.blockCount() or end != index) return error.InvalidBlockPlan;
    if (writer.bit_index != 0) writer.alignToByte();
}
