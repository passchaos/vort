const std = @import("std");
const testing = std.testing;
const allocator = testing.allocator;
const guard_len = 32;
const poison: u8 = 0xa5;

fn randomBytes(random: *u32, output: []u8) void {
    for (output) |*byte| {
        random.* = random.* *% 1664525 +% 1013904223;
        byte.* = 64 + @as(u8, @intCast((random.* >> 24) & 63));
    }
}

/// Reproduce the pinned libzstd 1.6.0 fixture's documented plaintext.
fn expectedPlain() ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var random: u32 = 0x12345678;
    var chunks: [48][173]u8 = undefined;
    for (&chunks, 0..) |*chunk, index| randomBytes(&random, chunk[0 .. 32 + 3 * index]);
    for (0..320) |index| {
        var unique: [26]u8 = undefined;
        randomBytes(&random, unique[0 .. 20 + index % 7]);
        try output.appendSlice(allocator, unique[0 .. 20 + index % 7]);
        const selected = (17 * index + index / 11) % chunks.len;
        const length = 32 + 3 * selected;
        try output.appendSlice(allocator, chunks[selected][0..@min(length, 12 + (13 * index) % length)]);
    }
    var tail: [31]u8 = undefined;
    randomBytes(&random, &tail);
    try output.appendSlice(allocator, &tail);
    return output.toOwnedSlice(allocator);
}

fn Prepared(comptime S: type) type {
    return struct {
        wire: []u8,
        block: []const u8,
        plain: []u8,
        section: S.Section,
        spec: S.Spec,
        frame: S.FrameState,

        fn deinit(self: @This()) void {
            allocator.free(self.plain);
            allocator.free(self.wire);
        }
    };
}

fn prepare(comptime S: type) !Prepared(S) {
    const hex = std.mem.trim(u8, @embedFile("testdata/libzstd-parser-proven-generic.frame.hex"), " \r\n\t");
    const wire = try allocator.alloc(u8, hex.len / 2);
    errdefer allocator.free(wire);
    _ = try std.fmt.hexToBytes(wire, hex);
    const header = try S.firstBlock(wire);
    try testing.expect(header.last);
    const block = wire[header.payload_offset..][0..header.payload_len];
    var frame: S.FrameState = .{};
    const section = try S.parseLiterals(block, &frame);
    var position = section.sequence_payload_offset;
    var spec = try S.parseSpec(block, &position, section.sequence_count);
    inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |name| {
        const table = &@field(spec, name);
        @memset(table.entries[table.len..], std.mem.zeroes(@TypeOf(table.entries[0])));
        try testing.expectEqual(@as(usize, 1) << @intCast(table.accuracy_log), table.len);
        for (table.entries[0..table.len]) |symbol| {
            const mask = (@as(usize, 1) << @intCast(symbol.state_bits)) - 1;
            try testing.expect(@as(usize, symbol.next_state) + mask < table.len);
        }
    }
    if (frame.previous_huffman_tree) |*tree| {
        @memset(tree.nodes[@as(usize, tree.symbol_count_minus_one) + 1 ..], std.mem.zeroes(@TypeOf(tree.nodes[0])));
    }
    try testing.expect(section.kind == .compressed and section.huffman_streams == .four);
    try testing.expect(spec.ll_mode == .compressed and spec.ml_mode == .compressed and spec.of_mode == .compressed);
    try testing.expectEqual(@as(usize, 12230), section.regenerated_size);
    try testing.expectEqual(@as(usize, 368), section.sequence_count);
    try testing.expectEqual(@as(usize, 10380), header.payload_len);
    try testing.expect(S.admit(&spec));
    return .{ .wire = wire, .block = block, .plain = try expectedPlain(), .section = section, .spec = spec, .frame = frame };
}

fn initialState(comptime S: type, fixture: *const Prepared(S), bytes: []const u8) !S.State {
    return S.initState(&fixture.spec, fixture.section.sequence_count, try S.Reader.init(bytes), .{ 1, 4, 8 });
}

fn expectState(comptime S: type, expected: *const S.State, actual: *const S.State) !void {
    try testing.expect(expected.spec == actual.spec);
    try testing.expect(expected.reader.bytes.ptr == actual.reader.bytes.ptr);
    try testing.expectEqualSlices(u8, expected.reader.bytes, actual.reader.bytes);
    inline for (.{ "ll_state", "ml_state", "of_state", "remaining", "repeated_offsets" }) |name|
        try testing.expectEqual(@field(expected, name), @field(actual, name));
    try testing.expectEqual(expected.reader.remaining_bits, actual.reader.remaining_bits);
}

fn activeBound(state: anytype) usize {
    const spec = state.spec;
    const ll = spec.literal_fse.entries[state.ll_state];
    const of = spec.offset_fse.entries[state.of_state];
    const ml = spec.match_fse.entries[state.ml_state];
    return @as(usize, ll.additional_bits) + of.additional_bits + ml.additional_bits + ll.state_bits + of.state_bits + ml.state_bits;
}

/// Only the parser-proven, nonfinal prefix calls readBulk. Primitive and final
/// tails use the original read function; executor tests verify the production
/// handoff independently against the original complete split loop.
fn compareReader(comptime S: type, initial: S.State, require_success: bool) !void {
    var expected = initial;
    var actual = initial;
    const before = initial.spec.*;
    var bulk_reads: usize = 0;
    var tail_reads: usize = 0;
    while (expected.remaining != 0) {
        const bulk = actual.remaining > 1 and actual.reader.remaining_bits >= 64 and activeBound(&actual) <= 56;
        const reference = S.readReference(&expected);
        const candidate = if (bulk) S.readBulk(&actual) else S.readReference(&actual);
        if (bulk) bulk_reads += 1 else tail_reads += 1;
        if (reference) |sequence| {
            try testing.expectEqualDeep(sequence, try candidate);
        } else |err| {
            try testing.expectError(err, candidate);
            try expectState(S, &expected, &actual);
            try testing.expectEqualDeep(before, initial.spec.*);
            try testing.expect(!require_success);
            return;
        }
        try expectState(S, &expected, &actual);
    }
    if (require_success) {
        try testing.expect(bulk_reads > 1 and tail_reads != 0);
        try testing.expectEqual(@as(usize, 0), actual.reader.remaining_bits);
    }
    try testing.expectError(error.CorruptFrame, S.readReference(&expected));
    try testing.expectError(error.CorruptFrame, S.readReference(&actual));
    try expectState(S, &expected, &actual);
    try testing.expectEqualDeep(before, initial.spec.*);
}

fn compareExecutor(comptime S: type, fixture: *const Prepared(S), initial: S.State, frame: S.FrameState, capacity: usize, frame_start: usize, continuation: S.Continuation, required_error: ?anyerror, check_plain: bool, attempts: usize) !void {
    const length = guard_len + @max(capacity, fixture.plain.len + 4) + guard_len;
    const expected_backing = try allocator.alloc(u8, length);
    defer allocator.free(expected_backing);
    const actual_backing = try allocator.alloc(u8, length);
    defer allocator.free(actual_backing);
    @memset(expected_backing, poison);
    @memset(actual_backing, poison);
    @memcpy(expected_backing[guard_len..][0..4], "seed");
    @memcpy(actual_backing[guard_len..][0..4], "seed");
    var expected_written: usize = 4;
    var actual_written: usize = 4;
    var expected_state = initial;
    var actual_state = initial;
    var expected_frame = frame;
    var actual_frame = frame;
    const before = initial.spec.*;
    for (0..attempts) |attempt| {
        const reference = S.executeReference(fixture.section, expected_backing[guard_len..][0..capacity], &expected_written, frame_start, &expected_frame, continuation, &expected_state);
        const candidate = S.executeCandidate(fixture.section, actual_backing[guard_len..][0..capacity], &actual_written, frame_start, &actual_frame, continuation, &actual_state);
        if (reference) |accepted| {
            try testing.expectEqual(accepted, try candidate);
            if (attempt == 0) try testing.expect(required_error == null);
            if (check_plain) {
                try testing.expect(accepted);
                try testing.expectEqual(fixture.plain.len + 4, actual_written);
                try testing.expectEqualSlices(u8, fixture.plain, actual_backing[guard_len + 4 ..][0..fixture.plain.len]);
            }
        } else |err| {
            try testing.expectError(err, candidate);
            if (attempt == 0 and required_error != null) try testing.expectEqual(required_error.?, err);
            try testing.expect(!check_plain);
            try testing.expectEqualDeep(frame, actual_frame);
        }
        try testing.expectEqual(expected_written, actual_written);
        try testing.expectEqualSlices(u8, expected_backing, actual_backing);
        try expectState(S, &expected_state, &actual_state);
        try testing.expectEqualDeep(expected_frame, actual_frame);
        try testing.expectEqualDeep(before, initial.spec.*);
    }
    for (actual_backing[0..guard_len]) |byte| try testing.expectEqual(poison, byte);
    for (actual_backing[guard_len + capacity ..]) |byte| try testing.expectEqual(poison, byte);
    if (continuation == .terminal) try testing.expectEqualDeep(frame, actual_frame);
}

fn offsetEdges(comptime S: type, fixture: *const Prepared(S)) !void {
    const bytes = [_]u8{0} ** 16;
    for ([_]bool{ false, true }) |literal_zero| {
        // The real fixture's tables need not contain repcode or zero-LL
        // symbols. Explicit complete singleton tables isolate those contracts
        // while keeping every FSE state and transition within its table.
        var spec = fixture.spec;
        inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |name| {
            const table = &@field(spec, name);
            const symbol: @TypeOf(table.entries[0]) = .{
                .base = if (name[0] == 'l') @intFromBool(!literal_zero) else if (name[0] == 'm') 3 else 0,
                .additional_bits = if (name[0] == 'o') 0 else 1,
                .next_state = 0,
                .state_bits = 0,
            };
            table.entries = @splat(symbol);
            table.len = 1;
            table.accuracy_log = 0;
            const mask = (@as(usize, 1) << @intCast(symbol.state_bits)) - 1;
            try testing.expect(@as(usize, symbol.next_state) + mask < table.len);
        }
        try testing.expect(S.admit(&spec));
        const before = spec;
        const initial: S.State = .{ .spec = &spec, .reader = .{ .bytes = &bytes, .remaining_bits = 128 }, .remaining = 2, .ll_state = 0, .of_state = 0, .ml_state = 0, .repeated_offsets = .{ 1, 4, 8 } };
        try testing.expect(activeBound(&initial) <= 56);
        var expected = initial;
        var actual = initial;
        const sequence = try S.readReference(&expected);
        try testing.expectEqualDeep(sequence, try S.readBulk(&actual));
        try expectState(S, &expected, &actual);
        try testing.expectEqual(@as(usize, @intFromBool(!literal_zero)), sequence.literal_len);
        try testing.expectEqual(@as(usize, 3), sequence.match_len);
        try testing.expectEqual(@as(usize, if (literal_zero) 4 else 1), sequence.match_offset);
        try testing.expectEqual(@as(usize, 126), actual.reader.remaining_bits);
        try testing.expectEqual(@as(usize, 1), actual.remaining);
        var invalid = initial;
        invalid.repeated_offsets = if (literal_zero) .{ 1, 0, 8 } else .{ 0, 4, 8 };
        expected = invalid;
        actual = invalid;
        try testing.expectError(error.InvalidMatch, S.readReference(&expected));
        try testing.expectError(error.InvalidMatch, S.readBulk(&actual));
        try expectState(S, &expected, &actual);
        // ML and LL extras publish before resolving the zero repeat offset.
        try testing.expectEqual(@as(usize, 126), actual.reader.remaining_bits);
        try testing.expectEqual(@as(usize, 2), actual.remaining);
        if (literal_zero) try testing.expectEqual([3]usize{ 0, 1, 8 }, actual.repeated_offsets);
        try compareExecutor(S, fixture, invalid, fixture.frame, fixture.plain.len + 28, 4, .followed_by_block, error.InvalidMatch, false, 2);
        var no_history = initial;
        no_history.repeated_offsets = .{ 1 << 20, 1 << 20, 8 };
        try compareExecutor(S, fixture, no_history, fixture.frame, fixture.plain.len + 28, 4, .terminal, error.InvalidMatch, false, 1);
        try testing.expectEqualDeep(before, spec);
    }
}

pub fn checkCounting(comptime S: type) !void {
    var fixture = try prepare(S);
    defer fixture.deinit();
    var expected = try initialState(S, &fixture, fixture.block[fixture.spec.bitstream_offset..]);
    var size = fixture.section.regenerated_size;
    while (expected.remaining != 0) {
        const sequence = try S.readReference(&expected);
        size += sequence.match_len;
    }
    try testing.expectEqual(fixture.plain.len, size);

    var frame = fixture.frame;
    try testing.expectEqual(size, try S.countBlock(fixture.block, fixture.section, 0, &frame, std.math.maxInt(u64), 0, null));
    try testing.expectEqual(expected.repeated_offsets, frame.repeated_offsets);
    const tables = frame.previous_tables.?;
    inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |name| {
        const actual_table = &@field(tables, name);
        const expected_table = &@field(fixture.spec, name);
        try testing.expectEqual(expected_table.accuracy_log, actual_table.accuracy_log);
        try testing.expectEqualSlices(@TypeOf(actual_table.entries[0]), expected_table.entries[0..expected_table.len], actual_table.entries[0..actual_table.len]);
    }

    var limited = fixture.frame;
    try testing.expectError(error.InvalidMatch, S.countBlock(fixture.block, fixture.section, 0, &limited, 0, 0, null));
    try testing.expectEqual(fixture.frame.repeated_offsets, limited.repeated_offsets);
    try testing.expect(limited.previous_tables == null);
}

pub fn check(comptime S: type) !void {
    const fixture = try prepare(S);
    defer fixture.deinit();
    const bytes = fixture.block[fixture.spec.bitstream_offset..];
    const initial = try initialState(S, &fixture, bytes);
    try compareReader(S, initial, true);
    var first_probe = initial;
    const first = try S.readReference(&first_probe);
    for ([_]S.Continuation{ .terminal, .followed_by_block }) |continuation| for ([_]bool{ false, true }) |retain| {
        var frame = fixture.frame;
        frame.retain_sequence_tables = retain;
        S.snapshotTables(&frame.previous_tables, &fixture.spec);
        try compareExecutor(S, &fixture, initial, frame, fixture.plain.len + 28, 4, continuation, null, true, 1);
        for ([_]usize{ 4, 4 + first.literal_len, 4 + first.literal_len + first.match_len - 1, fixture.plain.len + 3 }) |capacity| {
            try compareExecutor(S, &fixture, initial, frame, capacity, 4, continuation, error.OutputTooSmall, false, 2);
        }
    };
    try compareExecutor(S, &fixture, initial, fixture.frame, fixture.plain.len + 28, 5, .terminal, error.CorruptFrame, false, 2);
    for ([_]usize{ 0, 1, 63, 64, 65 }) |bits| {
        var truncated = initial;
        truncated.reader.remaining_bits = bits;
        try compareReader(S, truncated, false);
        try compareExecutor(S, &fixture, truncated, fixture.frame, fixture.plain.len + 28, 4, .followed_by_block, if (bits == 0) error.TruncatedFrame else null, false, 2);
    }
    for ([_]usize{ bytes.len / 3, bytes.len - 1 }) |length| {
        for ([_][]const u8{ bytes[0..length], bytes[bytes.len - length ..] }) |shortened| {
            const state = initialState(S, &fixture, shortened) catch continue;
            try compareReader(S, state, false);
        }
    }
    try offsetEdges(S, &fixture);
}

/// Exercise the actual preflight handoff over retained tables, including the
/// physical and final sequence boundaries and the state left on an error.
pub fn checkWindow(comptime S: type) !void {
    const fixture = try prepare(S);
    defer fixture.deinit();
    var frame = fixture.frame;
    var start: S.WindowStart = undefined;
    try testing.expectEqual(fixture.plain.len, try S.countBlock(fixture.block, fixture.section, 0, &frame, std.math.maxInt(u64), 0, &start));
    try testing.expectEqual(@import("builtin").cpu.arch == .x86_64, start.proven_width);
    const initial = try initialState(S, &fixture, fixture.block[fixture.spec.bitstream_offset..]);
    const tables = &frame.previous_tables.?;
    const full_bits = start.cursor.reader.remaining_bits;
    for ([_]usize{ 0, 1, 63, 64, 65, full_bits }) |bits| {
        for ([_]usize{ 1, start.cursor.remaining }) |remaining| {
            var expected = initial;
            expected.reader.remaining_bits = bits;
            expected.remaining = remaining;
            var actual = start.cursor;
            actual.reader.remaining_bits = bits;
            actual.remaining = remaining;
            while (expected.remaining != 0) {
                const ordinary = S.readReference(&expected);
                const candidate = if (start.proven_width) S.readWindow(tables, &actual) else S.readWindowReference(tables, &actual);
                if (ordinary) |sequence| {
                    try testing.expectEqualDeep(sequence, try candidate);
                } else |err| {
                    try testing.expectError(err, candidate);
                    try expectWindowCursor(expected, actual);
                    break;
                }
                try expectWindowCursor(expected, actual);
            }
        }
    }
}

fn expectWindowCursor(expected: anytype, actual: anytype) !void {
    inline for (.{ "reader", "remaining", "ll_state", "ml_state", "of_state", "repeated_offsets" }) |field|
        try testing.expectEqualDeep(@field(expected, field), @field(actual, field));
}
