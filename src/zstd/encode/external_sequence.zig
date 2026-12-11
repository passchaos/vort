//! Frame encoding from caller-supplied LZ77 matches over immutable plaintext.
const std = @import("std");
const Record = @import("../match/controlled_source.zig").Record;
const Count = @import("../../core.zig").StreamCount;
const visibleHistory = @import("../frame/count.zig").visibleHistory;
const total = @import("total_budget.zig");
const publication = @import("frame_publication.zig");

/// Match preceded by `literal_len` bytes, using an absolute backward distance.
/// In explicit mode, zero match length and offset delimit a block and
/// `literal_len` specifies that block's trailing literals.
pub const Sequence = struct {
    literal_len: usize = 0,
    match_len: usize = 0,
    offset: usize = 0,
};

pub fn Options(comptime Format: type, comptime Dictionary: type) type {
    return struct {
        format: Format = .standard,
        content_checksum: bool = true,
        include_content_size: bool = true,
        include_dictionary_id: bool = true,
        dictionary: ?Dictionary = null,
        window_log: ?u6 = null,
        block_size_max: usize = std.compress.zstd.block_size_max,
        /// Requested heap for the whole operation, including the staged frame.
        max_total_working_memory: ?usize = null,
        memory_profile: ?*total.EncodeMemoryProfile = null,
        block_delimiters: enum {
            /// Divide plaintext by the effective block size, splitting matches
            /// as needed. Uncovered plaintext and fragments that cannot be
            /// encoded as a match become literals.
            implicit,
            /// Each block requires a delimiter, including the final block, and
            /// the delimited blocks must cover the entire plaintext. Empty
            /// plaintext with no records produces one empty block.
            explicit,
        } = .implicit,
    };
}

pub fn Encoder(comptime Codec: type) type {
    const Block = Codec.Block;
    return struct {
        /// Allocate a frame, checking each sequence's geometry and match bytes.
        /// Distances must fit the advertised history and the 32-bit wire
        /// offset code. Result ownership passes to the caller on success.
        pub fn alloc(allocator: std.mem.Allocator, input: []const u8, sequences: []const Sequence, options: Codec.Options) Block.Error![]u8 {
            var entry = try total.Entry.init(allocator, options);
            defer entry.deinit();
            const tracked = entry.allocator();
            var frame: std.ArrayList(u8) = .empty;
            defer frame.deinit(tracked);
            writeFrame(tracked, &frame, input, sequences, options) catch |err| return @errorCast(entry.mapError(err));
            const owned = frame.toOwnedSlice(tracked) catch |err| return @errorCast(entry.mapError(err));
            errdefer tracked.free(owned);
            try entry.releaseOwned(owned.len);
            return owned;
        }

        /// Append a complete frame. The input may borrow from `out`. Failure
        /// preserves `out`'s bytes and allocation.
        pub fn append(allocator: std.mem.Allocator, out: *std.ArrayList(u8), input: []const u8, sequences: []const Sequence, options: Codec.Options) Block.Error!void {
            var entry = try total.Entry.init(allocator, options);
            defer entry.deinit();
            const tracked = entry.allocator();
            var frame: std.ArrayList(u8) = .empty;
            defer frame.deinit(tracked);
            writeFrame(tracked, &frame, input, sequences, options) catch |err| return @errorCast(entry.mapError(err));
            try publication.appendFrame(&entry, out, frame.items);
        }

        fn writeFrame(allocator: std.mem.Allocator, out: *std.ArrayList(u8), input: []const u8, sequences: []const Sequence, options: Codec.Options) Block.Error!void {
            if (options.block_size_max == 0 or options.block_size_max > std.compress.zstd.block_size_max)
                return error.InvalidBlockPlan;
            const dictionary = options.dictionary;
            const frame_options: Block.Options = .{
                .format = options.format,
                .content_checksum = options.content_checksum,
                .include_content_size = options.include_content_size,
                .include_dictionary_id = options.include_dictionary_id,
                .dictionary_id = if (dictionary) |dict| dict.id else 0,
                .window_log = options.window_log,
            };
            var state: Block.State = .{};
            try Block.ensureState(&state, dictionary);
            try Block.writeHeader(allocator, out, input.len, frame_options);
            const header = try Codec.inspectHeader(out.items, options.format);
            const block_limit = @min(options.block_size_max, header.block_size_max);
            var cursor: Cursor = .{
                .input = input,
                .sequences = sequences,
                .dictionary = if (dictionary) |dict| dict.content else &.{},
                .window = header.window_size,
            };
            var records: std.ArrayList(Record) = .empty;
            defer records.deinit(allocator);
            var scratch: Block.SequenceScratch = .{};
            defer Codec.deinitSequenceScratch(&scratch, allocator);
            var block_scratch: Block.BlockScratch = .{};
            defer block_scratch.deinit(allocator);
            while (true) {
                const start = cursor.position;
                records.clearRetainingCapacity();
                const last = switch (options.block_delimiters) {
                    .explicit => try cursor.explicitBlock(allocator, &records, block_limit),
                    .implicit => try cursor.implicitBlock(allocator, &records, block_limit),
                };
                const block = input[start..cursor.position];
                if (block.len == 0 or Block.rle(block)) {
                    try Block.writeRaw(allocator, out, block, last);
                } else {
                    _ = try Codec.writeRecordBlock(allocator, out, block, last, &state, records.items, &scratch, &block_scratch);
                }
                if (last) break;
            }
            try Block.writeChecksum(allocator, out, input, frame_options);
        }
    };
}

const Cursor = struct {
    const Error = std.mem.Allocator.Error || error{ InvalidBlockPlan, InvalidMatch };
    const Match = struct { start: usize, end: usize, offset: usize };

    input: []const u8,
    sequences: []const Sequence,
    dictionary: []const u8,
    window: u64,
    position: usize = 0,
    index: usize = 0,
    pending: ?Match = null,

    fn explicitBlock(self: *Cursor, allocator: std.mem.Allocator, records: *std.ArrayList(Record), limit: usize) Error!bool {
        // An empty input with no records still needs its terminal block.
        if (self.sequences.len == 0 and self.input.len == 0) return true;
        const block_start = self.position;
        while (self.index < self.sequences.len) {
            const sequence = self.sequences[self.index];
            self.index += 1;
            const match_start = try self.literalEnd(sequence.literal_len);
            if (sequence.match_len == 0 and sequence.offset == 0) {
                if (match_start - block_start > limit) return error.InvalidBlockPlan;
                self.position = match_start;
                const last = self.index == self.sequences.len;
                if (last and self.position != self.input.len) return error.InvalidBlockPlan;
                return last;
            }
            const match = try self.matchRange(sequence, match_start);
            if (match.end - block_start > limit) return error.InvalidBlockPlan;
            try self.validateMatch(match);
            try appendRecord(allocator, records, block_start, match);
            self.position = match.end;
        }
        return error.InvalidBlockPlan;
    }

    fn implicitBlock(self: *Cursor, allocator: std.mem.Allocator, records: *std.ArrayList(Record), limit: usize) Error!bool {
        const block_start = self.position;
        const block_end = block_start + @min(limit, self.input.len - block_start);
        while (self.position < block_end) {
            if (self.pending == null) {
                if (self.index == self.sequences.len) {
                    self.position = block_end;
                    break;
                }
                const sequence = self.sequences[self.index];
                self.index += 1;
                if (sequence.match_len == 0 and sequence.offset == 0) return error.InvalidBlockPlan;
                const match = try self.matchRange(sequence, try self.literalEnd(sequence.literal_len));
                try self.validateMatch(match);
                self.pending = match;
            }

            const match = self.pending.?;
            self.position = @max(self.position, @min(match.start, block_end));
            if (self.position == block_end) break;
            const end = @min(match.end, block_end);
            // Recheck visibility at the new start when a dictionary match is
            // split across the point at which the frame fills its window.
            if (end - self.position >= 3 and match.offset <= self.visibleAt(self.position))
                try appendRecord(allocator, records, block_start, .{ .start = self.position, .end = end, .offset = match.offset });
            self.position = end;
            if (end == match.end) self.pending = null;
        }
        const last = self.position == self.input.len;
        if (last and self.index != self.sequences.len) return error.InvalidBlockPlan;
        return last;
    }

    fn literalEnd(self: Cursor, length: usize) Error!usize {
        if (length > self.input.len - self.position) return error.InvalidBlockPlan;
        return self.position + length;
    }

    fn matchRange(self: Cursor, sequence: Sequence, start: usize) Error!Match {
        if (sequence.match_len > self.input.len - start) return error.InvalidBlockPlan;
        if (sequence.match_len < 3 or sequence.offset == 0) return error.InvalidMatch;
        return .{ .start = start, .end = start + sequence.match_len, .offset = sequence.offset };
    }

    fn visibleAt(self: Cursor, position: usize) usize {
        return visibleHistory(@as(Count, position), self.dictionary.len, self.window);
    }

    fn validateMatch(self: Cursor, match: Match) Error!void {
        // The emitter supports absolute offset symbols 2 through 31.
        if (match.offset > std.math.maxInt(u32) - 3 or match.offset > self.visibleAt(match.start))
            return error.InvalidMatch;
        const bytes = self.input[match.start..match.end];
        if (match.offset <= match.start) {
            // With immutable plaintext the same comparison proves both
            // disjoint and overlapping matches, including small distances.
            const start = match.start - match.offset;
            if (!std.mem.eql(u8, bytes, self.input[start..][0..bytes.len])) return error.InvalidMatch;
        } else {
            const dictionary_distance = match.offset - match.start;
            const dictionary_len = @min(dictionary_distance, bytes.len);
            const start = self.dictionary.len - dictionary_distance;
            if (!std.mem.eql(u8, bytes[0..dictionary_len], self.dictionary[start..][0..dictionary_len]) or
                !std.mem.eql(u8, bytes[dictionary_len..], self.input[0 .. bytes.len - dictionary_len])) return error.InvalidMatch;
        }
    }

    fn appendRecord(allocator: std.mem.Allocator, records: *std.ArrayList(Record), block_start: usize, match: Match) std.mem.Allocator.Error!void {
        const previous_end = if (records.getLastOrNull()) |last| last.match_end else 0;
        try records.append(allocator, .{
            .literal_len = match.start - block_start - previous_end,
            .distance = match.offset,
            .match_len = match.end - match.start,
            .match_end = match.end - block_start,
        });
    }
};
