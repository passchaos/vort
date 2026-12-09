//! Diagnostic separation of command selection from the planned wire writer.
//! This bounded inspector handles one standard compressed meta-block; it is
//! not a replacement decoder or a public streaming/transcoding interface.
const std = @import("std");
const distance_history = @import("../decoder/distance_history.zig");
const literal_context_split = @import("literal_context_split.zig");
const literal_entropy_plan = @import("literal_entropy_plan.zig");
const block_split_plan = @import("block_split_plan.zig");

pub const Stats = struct {
    framing_bits: u64 = 0,
    tree_header_bits: u64 = 0,
    command_bits: u64 = 0,
    literal_bits: u64 = 0,
    distance_bits: u64 = 0,
    literals: usize = 0,
    copies: usize = 0,
    copied_bytes: usize = 0,
    copy_len_2: usize = 0,
    copy_len_3: usize = 0,
    dictionary_copies: usize = 0,
    dictionary_bytes: usize = 0,
    literal_trees: usize = 0,
    literal_block_types: usize = 0,
    distance_trees: usize = 0,
    npostfix: u2 = 0,
    ndirect: u16 = 0,

    pub fn bits(self: Stats) u64 {
        return self.framing_bits + self.tree_header_bits + self.command_bits + self.literal_bits + self.distance_bits;
    }
};

pub fn Inspector(comptime Codec: type) type {
    return struct {
        pub const Command = Codec.Command;
        pub const Plan = struct {
            commands: []Command,
            window_bits: u5,
            stats: Stats,
            context: ?literal_context_split.Candidate,
            joint: ?literal_entropy_plan.Plan,

            pub fn deinit(self: Plan, allocator: std.mem.Allocator) void {
                allocator.free(self.commands);
                if (self.joint) |joint| joint.deinit(allocator);
            }
        };

        pub const encode = Codec.encode;
        pub const encodeFixedContext = Codec.encodeFixedContext;
        pub const encodeFixedJoint = Codec.encodeFixedJoint;
        pub const remodel = Codec.remodel;

        pub fn sameCommands(left: []const Command, right: []const Command) bool {
            if (left.len != right.len) return false;
            for (left, right) |a, b| {
                if (a.insert_start != b.insert_start or a.insert_len != b.insert_len or a.has_copy != b.has_copy) return false;
                if (!a.has_copy) continue;
                if (a.source != b.source or a.copy_len != b.copy_len) return false;
                if (a.isLz77() and a.distance != b.distance) return false;
                if (a.isStatic() and (a.dictionary_address != b.dictionary_address or a.dictionary_output_len != b.dictionary_output_len)) return false;
            }
            return true;
        }

        pub fn collect(allocator: std.mem.Allocator, input: []const u8, wire: []const u8) !Plan {
            if (input.len == 0 or input.len > 64 * 1024) return error.ProbeInputSize;
            const decoded = try Codec.decodeExact(allocator, wire, input.len);
            defer allocator.free(decoded);
            if (!std.mem.eql(u8, decoded, input)) return error.ProbeInputMismatch;

            var reader = Codec.Framing.Reader.init(wire);
            const window = try Codec.Framing.readWindow(&reader, .{});
            if (window.large) return error.ProbeLargeWindow;
            var stats: Stats = .{ .framing_bits = @intCast(reader.bitPosition()) };
            var commands: std.ArrayList(Command) = .empty;
            errdefer commands.deinit(allocator);
            var literal_types: std.ArrayList(u8) = .empty;
            defer literal_types.deinit(allocator);
            var literal_lengths: std.ArrayList(u32) = .empty;
            defer literal_lengths.deinit(allocator);
            const header = try allocator.create(Codec.Copy.Header);
            defer allocator.destroy(header);
            var cursor: usize = 0;
            var recent = Codec.initial_distances;
            var blocks: usize = 0;
            var context: ?literal_context_split.Candidate = null;
            while (true) {
                const start = reader.bitPosition();
                const block = try Codec.Framing.readMetaBlock(&reader);
                stats.framing_bits += @intCast(reader.bitPosition() - start);
                switch (block) {
                    .end => break,
                    .metadata, .uncompressed => return error.ProbeBlockShape,
                    .compressed => |meta| {
                        if (blocks != 0 or meta.decoded_len != input.len) return error.ProbeBlockShape;
                        blocks += 1;
                        const header_start = reader.bitPosition();
                        try Codec.readHeader(&reader, header, meta.decoded_len, meta.final);
                        stats.tree_header_bits += @intCast(reader.bitPosition() - header_start);
                        stats.literal_trees = header.compressed.literal_tree_count;
                        stats.literal_block_types = header.compressed.literal_block.block_type_count;
                        stats.distance_trees = header.compressed.distance_tree_count;
                        stats.npostfix = header.compressed.npostfix;
                        stats.ndirect = header.compressed.ndirect;
                        if (stats.literal_block_types == 1 and stats.literal_trees <= 64) context = .{
                            .mode = header.compressed.literal_context_modes[0],
                            .tree_count = @intCast(stats.literal_trees),
                            .context_map = header.compressed.literal_context_map[0..64].*,
                            .savings_bits = 0,
                        };
                        while (cursor < input.len) {
                            if (commands.items.len >= 2 * input.len + 64) return error.ProbeCommandLimit;
                            const command_start = reader.bitPosition();
                            const lengths = try Codec.Copy.readCommand(header, &reader);
                            stats.command_bits += @intCast(reader.bitPosition() - command_start);
                            if (lengths.insert_len > input.len - cursor) return error.InvalidBlockPlan;
                            var command: Command = .{ .insert_start = cursor, .insert_len = lengths.insert_len, .copy_len = lengths.copy_len };
                            const literal_start = reader.bitPosition();
                            for (0..lengths.insert_len) |_| {
                                const previous = if (cursor == 0) 0 else input[cursor - 1];
                                const second = if (cursor < 2) 0 else input[cursor - 2];
                                if (try Codec.Copy.readLiteral(header, &reader, previous, second) != input[cursor]) return error.ProbeInputMismatch;
                                const block_type: u8 = @intCast(header.compressed.literal_block.current_type);
                                if (literal_types.items.len == 0 or literal_types.items[literal_types.items.len - 1] != block_type) {
                                    try literal_types.append(allocator, block_type);
                                    try literal_lengths.append(allocator, 1);
                                } else literal_lengths.items[literal_lengths.items.len - 1] += 1;
                                cursor += 1;
                            }
                            stats.literals += lengths.insert_len;
                            stats.literal_bits += @intCast(reader.bitPosition() - literal_start);
                            if (cursor == input.len) {
                                try commands.append(allocator, command);
                                break;
                            }
                            const distance_start = reader.bitPosition();
                            var distance = recent[3];
                            var update_ring = false;
                            if (!lengths.implicit_last_distance) {
                                const decoded_distance = try Codec.Copy.readDistance(header, &reader, lengths.copy_len, &recent);
                                distance = decoded_distance.distance;
                                update_ring = decoded_distance.update_ring;
                            }
                            stats.distance_bits += @intCast(reader.bitPosition() - distance_start);
                            if (distance == 0) return error.InvalidMatch;
                            const maximum = @min(cursor, (@as(usize, 1) << window.bits) - 16);
                            command.has_copy = true;
                            if (distance > maximum) {
                                var scratch: [64]u8 = undefined;
                                const word = try Codec.Copy.dictionaryWord(distance, lengths.copy_len, maximum, &scratch);
                                if (word.len > input.len - cursor or !std.mem.eql(u8, word, input[cursor..][0..word.len])) return error.ProbeInputMismatch;
                                command.source = .static;
                                command.dictionary_address = distance - maximum - 1;
                                command.dictionary_output_len = word.len;
                                stats.dictionary_copies += 1;
                                stats.dictionary_bytes += word.len;
                                cursor += word.len;
                            } else {
                                if (lengths.copy_len > input.len - cursor) return error.InvalidMatch;
                                command.distance = distance;
                                for (0..lengths.copy_len) |i| if (input[cursor + i] != input[cursor + i - distance]) return error.ProbeInputMismatch;
                                if (update_ring) distance_history.push(&recent, distance);
                                stats.copies += 1;
                                stats.copied_bytes += lengths.copy_len;
                                stats.copy_len_2 += @intFromBool(lengths.copy_len == 2);
                                stats.copy_len_3 += @intFromBool(lengths.copy_len == 3);
                                cursor += lengths.copy_len;
                            }
                            try commands.append(allocator, command);
                        }
                        if (meta.final) break;
                    },
                }
            }
            if (blocks != 1 or cursor != input.len) return error.ProbeBlockShape;
            try Codec.Framing.checkEnd(reader);
            stats.framing_bits += @intCast(wire.len * 8 - reader.bitPosition());
            if (stats.bits() != wire.len * 8) return error.ProbeBitAccounting;
            var joint: ?literal_entropy_plan.Plan = null;
            errdefer if (joint) |active| active.deinit(allocator);
            if (stats.literals != 0) {
                const block_plan: block_split_plan.Plan = .{
                    .lengths = literal_lengths.items,
                    .types = literal_types.items,
                    .type_count = @intCast(stats.literal_block_types),
                    .estimated_bits = 0,
                };
                joint = try literal_entropy_plan.Plan.initCopy(
                    allocator,
                    block_plan,
                    header.compressed.literal_context_modes[0..stats.literal_block_types],
                    header.compressed.literal_context_map[0 .. stats.literal_block_types * 64],
                    @intCast(stats.literal_trees),
                    stats.literals,
                );
            }
            return .{ .commands = try commands.toOwnedSlice(allocator), .window_bits = window.bits, .stats = stats, .context = context, .joint = joint };
        }
    };
}
