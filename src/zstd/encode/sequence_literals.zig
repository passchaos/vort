//! Encode an explicit LZ77 parse from a packed literal stream.
const std = @import("std");
const core = @import("../../core.zig");
const count = core.stream_count;
const Count = core.StreamCount;
const XxHash64 = @import("../../checksum/xxh64_stream.zig").XxHash64;
const history = @import("../decode/history_workspace.zig");
const overlaps = @import("../decode/stable_output.zig").overlaps;
const Record = @import("../match/controlled_source.zig").Record;
const match_copy = @import("../sequence/match_copy.zig");
const external = @import("external_sequence.zig");
const Sequence = external.Sequence;
const total = @import("total_budget.zig");
const publication = @import("frame_publication.zig");

pub fn Options(comptime Format: type, comptime Dictionary: type) type {
    return struct {
        format: Format = .standard,
        content_checksum: bool = true,
        include_content_size: bool = true,
        include_dictionary_id: bool = true,
        dictionary: ?Dictionary = null,
        window_log: ?u6 = null,
        block_size_max: usize = std.compress.zstd.block_size_max,
        max_total_working_memory: ?usize = null,
        memory_profile: ?*total.EncodeMemoryProfile = null,
        /// Optional pledge for the length implied by literals and matches.
        expected_decoded_len: ?Count = null,
    };
}

pub fn Encoder(comptime Codec: type) type {
    const Block = Codec.Block;
    const WriteOptions = Codec.Options;
    return struct {
        /// Encode from ordered literal bytes and an explicitly delimited parse.
        /// A zero-length match and offset end each block, including the last.
        pub fn alloc(allocator: std.mem.Allocator, literals: []const u8, sequences: []const Sequence, options: WriteOptions) Block.Error![]u8 {
            try validateObservers(allocator, literals, sequences, options, null);
            var entry = try total.Entry.init(allocator, options);
            defer entry.deinit();
            const tracked = entry.allocator();
            var frame: std.ArrayList(u8) = .empty;
            defer frame.deinit(tracked);
            writeFrame(tracked, &frame, literals, sequences, options) catch |err| return @errorCast(entry.mapError(err));
            const owned = frame.toOwnedSlice(tracked) catch |err| return @errorCast(entry.mapError(err));
            errdefer tracked.free(owned);
            try entry.releaseOwned(owned.len);
            return owned;
        }

        /// Append a complete frame atomically. Literals and sequence records
        /// can borrow from the output allocation for this call.
        pub fn append(allocator: std.mem.Allocator, out: *std.ArrayList(u8), literals: []const u8, sequences: []const Sequence, options: WriteOptions) Block.Error!void {
            try validateObservers(allocator, literals, sequences, options, out);
            var entry = try total.Entry.init(allocator, options);
            defer entry.deinit();
            const tracked = entry.allocator();
            var frame: std.ArrayList(u8) = .empty;
            defer frame.deinit(tracked);
            writeFrame(tracked, &frame, literals, sequences, options) catch |err| return @errorCast(entry.mapError(err));
            try publication.appendFrame(&entry, out, frame.items);
        }

        fn writeFrame(allocator: std.mem.Allocator, out: *std.ArrayList(u8), literals: []const u8, sequences: []const Sequence, options: WriteOptions) Block.Error!void {
            if (options.block_size_max == 0 or options.block_size_max > std.compress.zstd.block_size_max)
                return error.InvalidBlockPlan;
            const dictionary = if (options.dictionary) |dict| dict.content else &.{};
            const geometry = try measure(literals.len, sequences, dictionary.len, options.block_size_max);
            if (options.expected_decoded_len) |len| if (len != geometry.decoded_len) return error.SizeMismatch;

            var state: Block.State = .{};
            try Block.ensureState(&state, options.dictionary);
            const frame_options = external.frameOptions(Block.Options, options);
            try Codec.writeHeader(allocator, out, @intCast(geometry.decoded_len), frame_options);
            const header = try Codec.inspectHeader(out.items, options.format);
            if (geometry.block_len > header.block_size_max) return error.InvalidBlockPlan;
            if (geometry.max_frame_distance > header.window_size) return error.InvalidMatch;
            if (geometry.last_dictionary_position) |position|
                if (position >= header.window_size) return error.InvalidMatch;
            var hash = XxHash64.init(0);
            if (sequences.len == 0) {
                try Block.writeRaw(allocator, out, "", true);
                return Codec.writeChecksum(allocator, out, frame_options, &hash);
            }

            const block = try allocator.alloc(u8, geometry.block_len);
            defer allocator.free(block);
            const history_bytes = try allocator.alloc(u8, geometry.history_len);
            defer allocator.free(history_bytes);
            var ring = try history.Binding.init(history_bytes);
            try ring.beginFrame(count.fromLocal(history_bytes.len), 0);
            var writer: external.BlockWriter(Codec) = .{};
            defer writer.deinit(allocator);
            var records: std.ArrayList(Record) = .empty;
            defer records.deinit(allocator);
            var literal_offset: usize = 0;
            var frame_offset: Count = 0;
            var written: usize = 0;
            for (sequences, 0..) |sequence, index| {
                @memcpy(block[written..][0..sequence.literal_len], literals[literal_offset..][0..sequence.literal_len]);
                literal_offset += sequence.literal_len;
                written += sequence.literal_len;
                if (sequence.match_len == 0) {
                    const last = index + 1 == sequences.len;
                    const plaintext = block[0..written];
                    try writer.write(allocator, out, plaintext, last, &state, records.items);
                    if (options.content_checksum) hash.update(plaintext);
                    if (!last) ring.append(plaintext);
                    frame_offset = try count.addLocal(frame_offset, written);
                    records.clearRetainingCapacity();
                    written = 0;
                } else {
                    try reconstructMatch(ring, dictionary, block, &written, frame_offset, sequence);
                    try records.append(allocator, .{
                        .literal_len = sequence.literal_len,
                        .distance = sequence.offset,
                        .match_len = sequence.match_len,
                        .match_end = written,
                    });
                }
            }
            try Codec.writeChecksum(allocator, out, frame_options, &hash);
        }

        fn validateObservers(allocator: std.mem.Allocator, literals: []const u8, sequences: []const Sequence, options: WriteOptions, out: ?*const std.ArrayList(u8)) Block.Error!void {
            if (options.memory_profile) |profile| try validateObserver(profile, literals, sequences, options.dictionary, out);
            if (try total.Lease.fromAllocator(allocator)) |inherited| {
                var lease = inherited;
                defer lease.deinit();
                if (lease.state.?.profile) |profile|
                    if (profile != options.memory_profile) try validateObserver(profile, literals, sequences, options.dictionary, out);
            }
        }

        fn validateObserver(profile: *const total.EncodeMemoryProfile, literals: []const u8, sequences: []const Sequence, dictionary: ?Block.Dictionary, out: ?*const std.ArrayList(u8)) error{InvalidBlockPlan}!void {
            const writes = std.mem.asBytes(profile);
            if (overlaps(writes, literals) or overlaps(writes, std.mem.sliceAsBytes(sequences))) return error.InvalidBlockPlan;
            if (out) |list| {
                if (overlaps(writes, std.mem.asBytes(list)) or overlaps(writes, list.allocatedSlice())) return error.InvalidBlockPlan;
            }
            if (dictionary) |dict| {
                if (overlaps(writes, dict.content)) return error.InvalidBlockPlan;
                if (dict.standard_bytes) |bytes| if (overlaps(writes, bytes)) return error.InvalidBlockPlan;
                if (dict.prepared) |prepared| if (overlaps(writes, std.mem.asBytes(prepared))) return error.InvalidBlockPlan;
            }
        }
    };
}

const Geometry = struct {
    decoded_len: Count = 0,
    block_len: usize = 0,
    history_len: usize = 0,
    max_frame_distance: usize = 0,
    last_dictionary_position: ?Count = null,
};

fn measure(literal_len: usize, sequences: []const Sequence, dictionary_len: usize, block_limit: usize) core.Error!Geometry {
    var geometry: Geometry = .{};
    var in_block: usize = 0;
    var consumed: usize = 0;
    for (sequences) |sequence| {
        if (sequence.literal_len > literal_len - consumed or sequence.literal_len > block_limit - in_block)
            return error.InvalidBlockPlan;
        in_block += sequence.literal_len;
        consumed += sequence.literal_len;
        const position = try count.addLocal(geometry.decoded_len, in_block);
        if (sequence.match_len == 0 and sequence.offset == 0) {
            geometry.decoded_len = position;
            geometry.block_len = @max(geometry.block_len, in_block);
            in_block = 0;
            continue;
        }
        if (sequence.match_len > block_limit - in_block) return error.InvalidBlockPlan;
        if (sequence.match_len < 3 or sequence.offset == 0 or sequence.offset > std.math.maxInt(u32) - 3)
            return error.InvalidMatch;
        if (sequence.offset > position) {
            const from_dictionary = sequence.offset - @as(usize, @intCast(position));
            if (from_dictionary > dictionary_len) return error.InvalidMatch;
            geometry.last_dictionary_position = position;
            if (sequence.match_len > from_dictionary)
                geometry.history_len = @max(geometry.history_len, @as(usize, @intCast(geometry.decoded_len)));
        } else {
            geometry.max_frame_distance = @max(geometry.max_frame_distance, sequence.offset);
            geometry.history_len = @max(geometry.history_len, sequence.offset -| in_block);
        }
        in_block += sequence.match_len;
    }
    if (in_block != 0 or consumed != literal_len) return error.InvalidBlockPlan;
    return geometry;
}

fn reconstructMatch(ring: history.Binding, dictionary: []const u8, output: []u8, written: *usize, frame_offset: Count, sequence: Sequence) core.Error!void {
    var remaining = sequence.match_len;
    const position = try count.addLocal(frame_offset, written.*);
    if (sequence.offset > position) {
        const distance = sequence.offset - @as(usize, @intCast(position));
        const take = @min(distance, remaining);
        @memcpy(output[written.*..][0..take], dictionary[dictionary.len - distance ..][0..take]);
        written.* += take;
        remaining -= take;
    }
    if (remaining != 0 and sequence.offset > written.*) {
        const distance = sequence.offset - written.*;
        const take = @min(distance, remaining);
        try ring.copyBack(distance, output[written.*..][0..take]);
        written.* += take;
        remaining -= take;
    }
    if (remaining != 0)
        match_copy.append(output, written, written.* - sequence.offset, remaining);
}

test "Zstd sequence literals encoding measures decoded geometry past four GiB" {
    const limit = std.compress.zstd.block_size_max;
    const boundary: u64 = @as(u64, 1) << 32;
    const block_count: usize = @intCast(boundary / limit + 1);
    const sequences = try std.testing.allocator.alloc(Sequence, 2 * block_count);
    defer std.testing.allocator.free(sequences);
    for (0..block_count) |i| {
        sequences[2 * i] = .{ .match_len = limit, .offset = 1 };
        sequences[2 * i + 1] = .{};
    }
    const geometry = try measure(0, sequences, 1, limit);
    try std.testing.expectEqual(@as(Count, @intCast(boundary + limit)), geometry.decoded_len);
    try std.testing.expectEqual(limit, geometry.block_len);
    try std.testing.expectEqual(@as(usize, 1), geometry.history_len);
    try std.testing.expectEqual(@as(?Count, 0), geometry.last_dictionary_position);
}
