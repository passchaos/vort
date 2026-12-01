//! Differential contracts across reference, linked C object and typed adapter.
const std = @import("std");
const t = std.testing;
const types = @import("decode_types.zig");
const abi = @import("wide10_abi.zig");
const adapter = @import("wide10_adapter.zig");
const huffman = @import("../../huffman.zig");
const bitstream = @import("../../bitstream.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;
const Header = types.MinimalCompressedHeader;
const Lookup = huffman.PackedLookup(10);
const guard_len = 16;
const poison = 0xa5;
const initial_ring = [4]usize{ 16, 15, 11, 4 };
const no_index = std.math.maxInt(u16);

extern fn vort_br_decode_wide10(request: *anyopaque) callconv(.c) c_int;
extern fn vort_br_decode_wide10_layout() callconv(.c) *const abi.Layout;

const Kind = enum {
    single_literal,
    two_literals,
    long_literal,
    implicit_copy,
    packed_distance,
    packed_copy_limit,
    command_switch,
    literal_switch,
    distance_switch,
    dictionary,
    dictionary_limit,
    invalid_literal,
    invalid_command,
};

const Case = struct {
    kind: Kind = .single_literal,
    input: []const u8 = &.{},
    bit_len: usize = 0,
    start_bit: u3 = 0,
    window_bits: u5 = 10,
    meta_end: usize = 1,
    prefix: []const u8 = "",
    expected_status: abi.Status = .ok,
    expected_payload: ?[]const u8 = null,
    expected_written: ?usize = null,
};

const State = struct {
    header: *Header,
    reader: FastReader,
    lookups: [1]Lookup,
    storage: [96]u8 = @splat(poison),
    written: usize,
    ring: [4]usize = initial_ring,

    fn init(case: Case) !State {
        const header = try t.allocator.create(Header);
        errdefer t.allocator.destroy(header);
        // Leave unused spare trees undefined. Runtime packed-tree expansion
        // also leaves unused table/prepared slots undefined by design.
        header.npostfix = 0;
        header.ndirect = 16;
        header.literal_tree_count = 1;
        header.distance_tree_count = 1;
        header.literal_block = .{};
        header.command_block = .{};
        header.distance_block = .{};
        @memset(header.literal_context_modes[0..2], 0);
        @memset(header.literal_context_map[0..128], 0);
        @memset(header.distance_context_map[0..8], 0);
        header.literal_trees[0] = .{ .single_symbol = 'a' };
        header.insert_copy_trees[0] = .{ .single_symbol = 8 };
        header.insert_copy_trees[1] = .{ .single_symbol = 8 };
        header.distance_trees[0] = .{ .single_symbol = 0 };
        header.distance_trees[1] = .{ .single_symbol = 17 };
        header.packed_literal_cache_indices = @splat(no_index);
        header.packed_literal_cache_next = 0;
        header.active_packed_insert_copy_tree_index = no_index;
        header.active_packed_distance_tree_index = no_index;
        // Standard NPOSTFIX=0, NDIRECT=16 alphabet: 16 short + 16 direct +
        // 48 regular symbols. Only this initialized metadata region is read.
        @memset(header.distance_extra_bits[0..80], 0);
        @memset(header.distance_offsets[0..80], 0);
        for (16..32) |symbol| header.distance_offsets[symbol] = @intCast(symbol - 15);
        for (32..80) |symbol| {
            const xcode = symbol - 32;
            const extra_bits: u5 = @intCast(1 + (xcode >> 1));
            header.distance_extra_bits[symbol] = extra_bits;
            header.distance_offsets[symbol] = ((@as(u32, 2) + @as(u32, @intCast(xcode & 1))) << extra_bits) - 4 + 17;
        }
        switch (case.kind) {
            .two_literals, .long_literal => {
                var lengths: [256]u4 = @splat(0);
                lengths['a'] = if (case.kind == .long_literal) 11 else 1;
                lengths['b'] = lengths['a'];
                header.literal_trees[0] = .{ .table = try huffman.HuffmanTable(256).init(&lengths) };
                if (case.kind == .two_literals) header.insert_copy_trees[0].single_symbol = 16;
            },
            .implicit_copy => header.insert_copy_trees[0].single_symbol = 0,
            .packed_distance, .packed_copy_limit => {
                header.insert_copy_trees[0].single_symbol = if (case.kind == .packed_copy_limit) 130 else 128;
                header.distance_tree_count = 65;
                @memset(header.distance_context_map[0..4], 64);
                var lengths: [types.max_distance_alphabet_size]u4 = @splat(0);
                lengths[0] = 1;
                lengths[17] = 1;
                const tree: types.PrefixCode(types.max_distance_alphabet_size) = .{ .table = try huffman.HuffmanTable(types.max_distance_alphabet_size).init(&lengths) };
                header.packed_distance_trees[0] = types.PackedPrefixCode(types.max_distance_alphabet_size).init(&tree);
            },
            .command_switch => {
                header.command_block = .{ .block_type_count = 2, .remaining = 0, .type_tree = .{ .single_symbol = 1 }, .length_tree = .{ .single_symbol = 0 } };
            },
            .literal_switch => {
                header.literal_block = .{ .block_type_count = 2, .remaining = 0, .type_tree = .{ .single_symbol = 1 }, .length_tree = .{ .single_symbol = 0 } };
            },
            .distance_switch => {
                header.insert_copy_trees[0].single_symbol = 128;
                header.distance_tree_count = 2;
                @memset(header.distance_context_map[4..8], 1);
                header.distance_block = .{ .block_type_count = 2, .remaining = 0, .type_tree = .{ .single_symbol = 1 }, .length_tree = .{ .single_symbol = 0 } };
            },
            .dictionary, .dictionary_limit => {
                header.insert_copy_trees[0].single_symbol = 130;
                header.distance_trees[0].single_symbol = 16;
            },
            .invalid_command => header.insert_copy_trees[0].single_symbol = 704,
            .single_literal, .invalid_literal => {},
        }
        var source = bitstream.BitReader.initBitLength(case.input, case.bit_len);
        source.bit_index = case.start_bit;
        var state = State{
            .header = header,
            .reader = FastReader.initFrom(source),
            .lookups = .{if (case.kind == .invalid_literal) try Lookup.initSingle(256) else if (header.literal_trees[0].single_symbol) |symbol| try Lookup.initSingle(symbol) else try Lookup.init(&header.literal_trees[0].table)},
            .written = case.prefix.len,
        };
        @memcpy(state.output(case)[0..case.prefix.len], case.prefix);
        return state;
    }

    fn deinit(self: *State) void {
        t.allocator.destroy(self.header);
    }

    fn output(self: *State, case: Case) []u8 {
        return self.storage[guard_len..][0..case.meta_end];
    }

    fn request(self: *State, case: Case) abi.Request {
        return abi.makeRequest(&self.reader, self.output(case), &self.written, case.meta_end, &self.ring, case.window_bits, self.header, &self.lookups);
    }
};

pub fn contracts(comptime Codec: type) !void {
    try t.expect(Codec.wide10_object_test_support.enabled);
    try layoutAndStatuses();
    try pair(Codec, .{ .expected_payload = "a" });
    // Real nonzero physical bytes remain beyond every logical bit endpoint.
    const literal_bits = [_]u8{ 0xfa, 0x5b, 0xed, 0xc3, 0x9d, 0x72, 0x86, 0xf1 };
    for (0..8) |start| {
        var expected: [2]u8 = undefined;
        for (&expected, 0..) |*byte, index| {
            const position = start + index;
            byte.* = if (((literal_bits[position / 8] >> @as(u3, @intCast(position % 8))) & 1) == 0) 'a' else 'b';
        }
        for (0..3) |available| {
            try pair(Codec, .{
                .kind = .two_literals,
                .input = &literal_bits,
                .bit_len = start + available,
                .start_bit = @intCast(start),
                .meta_end = 2,
                .expected_status = if (available == 2) .ok else .truncated_frame,
                .expected_payload = if (available == 2) &expected else null,
                .expected_written = available,
            });
        }
    }
    const long_bits = [_]u8{ 0, 4, 0xd7, 0xfa };
    for (0..12) |available| try pair(Codec, .{
        .kind = .long_literal,
        .input = &long_bits,
        .bit_len = available,
        .expected_status = if (available == 11) .ok else .truncated_frame,
        .expected_payload = if (available == 11) "b" else null,
        .expected_written = if (available == 11) 1 else 0,
    });
    try pair(Codec, .{ .kind = .implicit_copy, .prefix = "abcd", .meta_end = 6, .expected_payload = "abcdab" });
    try pair(Codec, .{ .kind = .implicit_copy, .window_bits = 24, .prefix = "abcd", .meta_end = 6, .expected_payload = "abcdab" });
    try pair(Codec, .{ .kind = .packed_distance, .input = &.{0xf1}, .bit_len = 1, .prefix = "abcd", .meta_end = 6, .expected_payload = "abcdcd" });
    try pair(Codec, .{ .kind = .packed_distance, .input = &.{0xf1}, .prefix = "abcd", .meta_end = 6, .expected_status = .truncated_frame, .expected_written = 4 });
    try pair(Codec, .{ .kind = .packed_copy_limit, .input = &.{0xf1}, .bit_len = 1, .prefix = "abcd", .meta_end = 6, .expected_status = .corrupt_frame, .expected_written = 4 });
    inline for (.{ Kind.command_switch, Kind.literal_switch, Kind.distance_switch }) |kind| {
        for (0..3) |available| try pair(Codec, .{
            .kind = kind,
            .input = &.{0xfc},
            .bit_len = available,
            .prefix = if (kind == .distance_switch) "abcd" else "",
            .meta_end = if (kind == .distance_switch) 6 else 1,
            .expected_status = if (available == 2) .ok else .truncated_frame,
            .expected_payload = if (available != 2) null else if (kind == .distance_switch) "abcdcd" else "a",
            .expected_written = if (available == 2) (if (kind == .distance_switch) 6 else 1) else (if (kind == .distance_switch) 4 else 0),
        });
    }
    // Canonical dictionary address zero, four-byte identity word "time".
    try pair(Codec, .{ .kind = .dictionary, .meta_end = 4, .expected_payload = "time" });
    try pair(Codec, .{ .kind = .dictionary_limit, .meta_end = 3, .expected_status = .corrupt_frame, .expected_written = 0 });
    try pair(Codec, .{ .kind = .invalid_literal, .expected_status = .invalid_huffman_code, .expected_written = 0 });
    try pair(Codec, .{ .kind = .invalid_command, .expected_status = .invalid_huffman_code, .expected_written = 0 });
    try invalidRequests();
    try undersizedAdapterLookup();
}

fn undersizedAdapterLookup() !void {
    const case: Case = .{};
    var expected = try State.init(case);
    defer expected.deinit();
    var adapted = try State.init(case);
    defer adapted.deinit();
    try t.expectError(error.InvalidStreamState, adapter.decode(&adapted.reader, adapted.output(case), &adapted.written, case.meta_end, &adapted.ring, case.window_bits, adapted.header, adapted.lookups[0..0]));
    try compareState(&expected, &adapted);
    try expectGuards(&adapted, case);
}

fn pair(comptime Codec: type, case: Case) !void {
    errdefer std.debug.print("wide10 kind={s} logical_bits={d} start={d}\n", .{ @tagName(case.kind), case.bit_len, case.start_bit });
    var reference = try State.init(case);
    defer reference.deinit();
    var object = try State.init(case);
    defer object.deinit();
    var adapted = try State.init(case);
    defer adapted.deinit();
    const reference_status = blk: {
        Codec.wide10_object_test_support.reference(&reference.reader, reference.output(case), &reference.written, case.meta_end, &reference.ring, case.window_bits, reference.header, &reference.lookups) catch |err| break :blk abi.fromError(err);
        break :blk abi.Status.ok;
    };
    var request = object.request(case);
    const object_status: abi.Status = @enumFromInt(vort_br_decode_wide10(&request));
    const adapter_status = blk: {
        adapter.decode(&adapted.reader, adapted.output(case), &adapted.written, case.meta_end, &adapted.ring, case.window_bits, adapted.header, &adapted.lookups) catch |err| break :blk abi.fromError(err);
        break :blk abi.Status.ok;
    };
    try t.expectEqual(case.expected_status, reference_status);
    try t.expectEqual(reference_status, object_status);
    try t.expectEqual(reference_status, adapter_status);
    try compareState(&reference, &object);
    try compareState(&reference, &adapted);
    try expectGuards(&reference, case);
    try expectGuards(&object, case);
    try expectGuards(&adapted, case);
    if (case.expected_written) |written| try t.expectEqual(written, object.written);
    if (case.expected_payload) |payload| {
        try t.expectEqual(payload.len, object.written);
        try t.expectEqualSlices(u8, payload, object.output(case)[0..object.written]);
    }
    switch (case.kind) {
        .packed_distance, .packed_copy_limit => {
            try t.expectEqual(@as(u16, 64), object.header.active_packed_distance_tree_index);
            try t.expect(object.header.active_packed_distance_tree.prepared);
            if (object_status != .truncated_frame) {
                const updated_ring = [4]usize{ 15, 11, 4, 2 };
                try t.expectEqualDeep(updated_ring, object.ring);
                // Even CorruptFrame after the push must publish the adapter's
                // local ring through its deferred caller-state writeback.
                try t.expectEqualDeep(updated_ring, adapted.ring);
            }
        },
        .command_switch => try switched(&object.header.command_block),
        .literal_switch => try switched(&object.header.literal_block),
        .distance_switch => try switched(&object.header.distance_block),
        .dictionary, .dictionary_limit, .implicit_copy => try t.expectEqualDeep(initial_ring, object.ring),
        else => {},
    }
}

fn switched(block: anytype) !void {
    try t.expectEqual(@as(u16, 1), block.current_type);
    try t.expectEqual(@as(u16, 0), block.previous_type);
    try t.expectEqual(@as(usize, 0), block.remaining);
}

fn expectGuards(state: *State, case: Case) !void {
    try t.expect(std.mem.allEqual(u8, state.storage[0..guard_len], poison));
    try t.expect(std.mem.allEqual(u8, state.storage[guard_len + case.meta_end ..], poison));
}

fn compareState(left: *const State, right: *const State) !void {
    try t.expectEqual(left.reader.input.ptr, right.reader.input.ptr);
    try t.expectEqual(left.reader.input.len, right.reader.input.len);
    try t.expectEqual(left.reader.bit_len, right.reader.bit_len);
    try t.expectEqual(left.reader.next_byte, right.reader.next_byte);
    try t.expectEqual(left.reader.bit_buffer, right.reader.bit_buffer);
    try t.expectEqual(left.reader.bit_count, right.reader.bit_count);
    try t.expectEqual(left.reader.bitPosition(), right.reader.bitPosition());
    try t.expectEqual(left.written, right.written);
    try t.expectEqualDeep(left.ring, right.ring);
    try t.expectEqualSlices(u8, &left.storage, &right.storage);
    try t.expectEqualSlices(u16, &left.lookups[0].slots, &right.lookups[0].slots);
    try compareHeader(left.header, right.header);
}

fn compareHeader(left: *const Header, right: *const Header) !void {
    inline for (.{ "npostfix", "ndirect", "literal_tree_count", "distance_tree_count", "packed_literal_cache_next", "active_packed_insert_copy_tree_index", "active_packed_distance_tree_index" }) |field|
        try t.expectEqual(@field(left, field), @field(right, field));
    try compareBlock(&left.literal_block, &right.literal_block);
    try compareBlock(&left.command_block, &right.command_block);
    try compareBlock(&left.distance_block, &right.distance_block);
    const literal_types = left.literal_block.block_type_count;
    const distance_types = left.distance_block.block_type_count;
    try t.expectEqualSlices(u2, left.literal_context_modes[0..literal_types], right.literal_context_modes[0..literal_types]);
    try t.expectEqualSlices(u8, left.literal_context_map[0 .. literal_types * 64], right.literal_context_map[0 .. literal_types * 64]);
    try t.expectEqualSlices(u8, left.distance_context_map[0 .. distance_types * 4], right.distance_context_map[0 .. distance_types * 4]);
    try comparePrefix(&left.literal_trees[0], &right.literal_trees[0]);
    for (0..left.command_block.block_type_count) |index| try comparePrefix(&left.insert_copy_trees[index], &right.insert_copy_trees[index]);
    for (0..distance_types) |index| try comparePrefix(&left.distance_trees[index], &right.distance_trees[index]);
    try t.expectEqualSlices(u5, left.distance_extra_bits[0..80], right.distance_extra_bits[0..80]);
    try t.expectEqualSlices(u32, left.distance_offsets[0..80], right.distance_offsets[0..80]);
    try t.expectEqualSlices(u16, &left.packed_literal_cache_indices, &right.packed_literal_cache_indices);
    if (left.active_packed_insert_copy_tree_index != no_index) try comparePrefix(&left.active_packed_insert_copy_tree, &right.active_packed_insert_copy_tree);
    if (left.active_packed_distance_tree_index != no_index) {
        const index = left.active_packed_distance_tree_index - types.inline_distance_tree_count;
        const packed_left = &left.packed_distance_trees[index];
        const packed_right = &right.packed_distance_trees[index];
        try t.expectEqual(packed_left.single_symbol_plus_one, packed_right.single_symbol_plus_one);
        try t.expectEqual(packed_left.active_entries, packed_right.active_entries);
        try t.expectEqualSlices(u8, &packed_left.lengths, &packed_right.lengths);
        try comparePrefix(&left.active_packed_distance_tree, &right.active_packed_distance_tree);
    }
    for (left.packed_literal_cache_indices, 0..) |index, slot| if (index != no_index) try comparePrefix(&left.packed_literal_cache[slot], &right.packed_literal_cache[slot]);
}

fn compareBlock(left: anytype, right: @TypeOf(left)) !void {
    inline for (.{ "block_type_count", "current_type", "previous_type", "remaining" }) |field|
        try t.expectEqual(@field(left, field), @field(right, field));
    try comparePrefix(&left.type_tree, &right.type_tree);
    try comparePrefix(&left.length_tree, &right.length_tree);
}

fn comparePrefix(left: anytype, right: @TypeOf(left)) !void {
    try t.expectEqual(left.single_symbol, right.single_symbol);
    try t.expectEqual(left.prepared, right.prepared);
    if (left.single_symbol == null) {
        try t.expectEqual(left.table.len, right.table.len);
        try t.expectEqual(left.table.max_bits, right.table.max_bits);
        for (left.table.entries[0..left.table.len], right.table.entries[0..right.table.len]) |a, b| try t.expectEqualDeep(a, b);
        try t.expectEqualSlices(u16, &left.table.first_by_bits, &right.table.first_by_bits);
        try t.expectEqualSlices(u16, &left.table.count_by_bits, &right.table.count_by_bits);
        try t.expectEqualSlices(u16, &left.table.first_code_by_bits, &right.table.first_code_by_bits);
    }
    // Packed single-symbol expansion intentionally leaves this storage undefined.
    if (left.prepared) try t.expectEqualSlices(u16, &left.prepared_lookup, &right.prepared_lookup);
}

fn layoutAndStatuses() !void {
    const remote = vort_br_decode_wide10_layout();
    try t.expect(abi.layoutMatches(remote));
    try t.expectEqualDeep(abi.localLayout(), remote.*);
    var mismatch = remote.*;
    mismatch.abi_version += 1;
    try t.expect(!abi.layoutMatches(&mismatch));
    mismatch = remote.*;
    mismatch.endian ^= 1;
    try t.expect(!abi.layoutMatches(&mismatch));
    inline for (.{ "request", "reader", "header", "literal_lookup", "last_distances", "status" }) |field| {
        inline for (.{ "size", "alignment", "fingerprint" }) |component| {
            mismatch = remote.*;
            @field(@field(mismatch, field), component) ^= 1;
            try t.expect(!abi.layoutMatches(&mismatch));
        }
    }
    const errors = [_]types.Error{
        error.OutputTooSmall,             error.InputTooSmall,             error.InvalidMagic,              error.UnsupportedVersion,
        error.TruncatedFrame,             error.CorruptFrame,              error.ChecksumMismatch,          error.SizeMismatch,
        error.IntegerOverflow,            error.InvalidDeflateBlockType,   error.StoredLengthMismatch,      error.BadZlibHeader,
        error.BadGzipHeader,              error.NeedDictionary,            error.DictionaryMismatch,        error.InvalidStreamState,
        error.InvalidHuffmanCode,         error.UnsupportedDeflateFeature, error.UnsupportedZstdFeature,    error.UnsupportedBrotliFeature,
        error.UnsupportedSnappyFeature,   error.InvalidMatch,              error.InvalidDynamicBlockHeader, error.InvalidBlockPlan,
        error.InvalidDictionaryTraining,  error.RangeOutOfBounds,          error.OutputLimitExceeded,       error.SearchLimitExceeded,
        error.TrailingData,               error.DuplicateDictionaryId,     error.InvalidDictionaryMetadata, error.OutOfMemory,
        error.WorkingMemoryLimitExceeded,
    };
    try t.expectEqual(@as(usize, 33), errors.len);
    try t.expectEqual(errors.len, @typeInfo(types.Error).error_set.?.len);
    try abi.toError(.ok);
    for (errors, 1..) |err, number| {
        const status = abi.fromError(err);
        try t.expectEqual(@as(c_int, @intCast(number)), @intFromEnum(status));
        try t.expectError(err, abi.toError(status));
    }
    for ([_]c_int{ -1, 34, std.math.maxInt(c_int) }) |number| try t.expectError(error.InvalidStreamState, abi.toError(@enumFromInt(number)));
}

fn invalidRequests() !void {
    const case: Case = .{};
    inline for (0..11) |invalid| {
        var expected = try State.init(case);
        defer expected.deinit();
        var object = try State.init(case);
        defer object.deinit();
        var request = object.request(case);
        switch (invalid) {
            0 => request.window_bits = 32,
            1 => request.meta_block_end = request.output_len + 1,
            2 => {
                object.written = 2;
                expected.written = 2;
            },
            3 => {
                object.header.literal_tree_count = 0;
                expected.header.literal_tree_count = 0;
            },
            4 => {
                object.header.distance_tree_count = 0;
                expected.header.distance_tree_count = 0;
            },
            5 => request.literal_lookup_count = 0,
            6 => request.reader = @ptrFromInt(@intFromPtr(request.reader) + 1),
            7 => request.header = @ptrFromInt(@intFromPtr(request.header) + 1),
            8 => request.literal_lookups = @ptrFromInt(@intFromPtr(request.literal_lookups) + 1),
            9 => {
                object.header.literal_tree_count = types.max_literal_context_trees + 1;
                expected.header.literal_tree_count = object.header.literal_tree_count;
            },
            10 => {
                object.header.distance_tree_count = types.max_distance_context_trees + 1;
                expected.header.distance_tree_count = object.header.distance_tree_count;
            },
            else => unreachable,
        }
        const request_before = request;
        try t.expectEqual(@intFromEnum(abi.Status.invalid_stream_state), vort_br_decode_wide10(&request));
        try t.expectEqualDeep(request_before, request);
        try compareState(&expected, &object);
        try expectGuards(&object, case);
    }
    var raw: [@sizeOf(abi.Request) + 8]u8 align(@alignOf(abi.Request)) = @splat(poison);
    const before = raw;
    try t.expectEqual(@intFromEnum(abi.Status.invalid_stream_state), vort_br_decode_wide10(@ptrCast(&raw[1])));
    try t.expectEqualSlices(u8, &before, &raw);
    // The typed adapter accepts u5, but this standard-window object must reject
    // values outside 10..24 before any payload progress or publication.
    for ([_]u5{ 0, 1, 3, 4, 9, 25, 31 }) |window_bits| {
        const invalid_case: Case = .{ .window_bits = window_bits };
        var expected = try State.init(invalid_case);
        defer expected.deinit();
        var object = try State.init(invalid_case);
        defer object.deinit();
        var adapted = try State.init(invalid_case);
        defer adapted.deinit();
        var request = object.request(invalid_case);
        const request_before = request;
        try t.expectEqual(@intFromEnum(abi.Status.invalid_stream_state), vort_br_decode_wide10(&request));
        try t.expectEqualDeep(request_before, request);
        try t.expectError(error.InvalidStreamState, adapter.decode(&adapted.reader, adapted.output(invalid_case), &adapted.written, invalid_case.meta_end, &adapted.ring, invalid_case.window_bits, adapted.header, &adapted.lookups));
        try compareState(&expected, &object);
        try compareState(&expected, &adapted);
        try expectGuards(&object, invalid_case);
        try expectGuards(&adapted, invalid_case);
    }
}
