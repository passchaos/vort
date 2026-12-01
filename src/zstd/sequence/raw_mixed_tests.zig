//! Fixed predefined/compressed/predefined reader and raw executor contracts.
//! Private root functions/types are injected; the scalar reader and generic
//! block loop remain independent oracles for fields and committed progress.
const std = @import("std");
const predefined = @import("predefined.zig");
const decode_policy = @import("decode_policy.zig");

const initial_offsets = [3]usize{ 1, 4, 8 };

const Coverage = struct {
    sequence_pairs: usize = 0,
    reader_errors: usize = 0,
    initialization_errors: usize = 0,
    grouped_candidates: usize = 0,
    bit_mutations: usize = 0,
    truncations: usize = 0,
    executor_pairs: usize = 0,
    executor_errors: usize = 0,
    generic_executor_pairs: usize = 0,
    direct_executor_pairs: usize = 0,
    kernel_retention_pairs: usize = 0,
    kernel_retention_errors: usize = 0,
    public_decodes: usize = 0,
};

fn expectReader(expected: anytype, actual: @TypeOf(expected)) !void {
    try std.testing.expect(expected.spec == actual.spec);
    try std.testing.expectEqual(expected.reader.remaining_bits, actual.reader.remaining_bits);
    try std.testing.expectEqualSlices(u8, expected.reader.bytes, actual.reader.bytes);
    try std.testing.expectEqual(expected.remaining, actual.remaining);
    try std.testing.expectEqual(expected.repeated_offsets, actual.repeated_offsets);
}

fn expectState(expected: anytype, actual: @TypeOf(expected)) !void {
    try expectReader(expected, actual);
    try std.testing.expectEqual(expected.ll_state, actual.ll_state);
    try std.testing.expectEqual(expected.of_state, actual.of_state);
    try std.testing.expectEqual(expected.ml_state, actual.ml_state);
}

fn compareRead(comptime Support: type, expected: *Support.State, actual: *Support.State, coverage: *Coverage) !?anyerror {
    if (actual.remaining != 0 and actual.ll_state < predefined.literal_symbols.len and
        actual.ml_state < predefined.match_symbols.len and actual.of_state < actual.spec.offset_fse.len)
    {
        const ll = predefined.literal_symbols[actual.ll_state];
        const ml = predefined.match_symbols[actual.ml_state];
        const of = actual.spec.offset_fse.entries[actual.of_state];
        const transitions: usize = if (actual.remaining == 1) 0 else @as(usize, ll.state_bits) + ml.state_bits + of.state_bits;
        const total = @as(usize, of.additional_bits) + ml.additional_bits + ll.additional_bits + transitions;
        if (total <= 56 and actual.reader.remaining_bits >= 64) coverage.grouped_candidates += 1;
    }
    const scalar = Support.readGeneric(expected);
    const specialized = Support.readSpecialized(actual, Support.resolveOffset);
    if (scalar) |sequence| {
        const mapped = try specialized;
        try std.testing.expectEqual(sequence.literal_len, mapped.literal_len);
        try std.testing.expectEqual(sequence.match_len, mapped.match_len);
        try std.testing.expectEqual(sequence.match_offset, mapped.match_offset);
        coverage.sequence_pairs += 1;
        try expectState(expected, actual);
        return null;
    } else |err| {
        try std.testing.expectError(err, specialized);
        try expectState(expected, actual);
        coverage.reader_errors += 1;
        return @as(?anyerror, err);
    }
}

fn compareReaders(comptime Support: type, initialized: Support.State, coverage: *Coverage) !?anyerror {
    var expected = initialized;
    var actual = initialized;
    while (expected.remaining != 0) {
        if (try compareRead(Support, &expected, &actual, coverage)) |err| return @as(?anyerror, err);
    }
    const exhausted = (try compareRead(Support, &expected, &actual, coverage)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(error.CorruptFrame, exhausted);
    return null;
}

fn compareEncoded(comptime Support: type, spec: *const Support.Codec.SequenceSpec, count: usize, bytes: []const u8, coverage: *Coverage) !?anyerror {
    const reader = Support.Reader.init(bytes) catch |err| {
        coverage.initialization_errors += 1;
        return @as(?anyerror, err);
    };
    const state = Support.initState(spec, count, reader, initial_offsets) catch |err| {
        coverage.initialization_errors += 1;
        return @as(?anyerror, err);
    };
    return compareReaders(Support, state, coverage);
}

fn Prepared(comptime Support: type) type {
    return struct {
        frame: []u8,
        block: []const u8,
        section: Support.Section,
        spec: Support.Codec.SequenceSpec,
        literals: []u8,
        output_len: usize,

        fn deinit(self: @This()) void {
            std.testing.allocator.free(self.literals);
            std.testing.allocator.free(self.frame);
        }

        fn rawSection(self: *const @This()) Support.Section {
            var section = self.section;
            section.kind = .raw;
            section.literal_payload_offset = 0;
            section.huffman_stream_offset = 0;
            section.huffman_streams = .none;
            section.huffman_tree = null;
            section.compressed_size = 0;
            return section;
        }
    };
}

fn prepare(comptime Support: type, comptime fixture_path: []const u8) !Prepared(Support) {
    const hex = @embedFile(fixture_path);
    var tokens = std.mem.tokenizeAny(u8, hex, " \r\n\t");
    var frame_len: usize = 0;
    while (tokens.next()) |token| {
        if (token.len & 1 != 0) return error.InvalidLength;
        frame_len = try std.math.add(usize, frame_len, token.len / 2);
    }
    const frame = try std.testing.allocator.alloc(u8, frame_len);
    errdefer std.testing.allocator.free(frame);
    tokens.reset();
    var frame_offset: usize = 0;
    while (tokens.next()) |token| {
        const length = token.len / 2;
        _ = try std.fmt.hexToBytes(frame[frame_offset..][0..length], token);
        frame_offset += length;
    }
    try std.testing.expectEqual(frame.len, frame_offset);
    const header = try Support.firstBlock(frame);
    const block = frame[header.payload_offset..][0..header.payload_len];
    var frame_state: Support.FrameState = .{};
    const section = try Support.Codec.parseLiterals(block, &frame_state);
    var offset = section.sequence_payload_offset;
    const spec = try Support.Codec.parseSequenceModes(block, &offset, section.sequence_count);
    const literals = try std.testing.allocator.alloc(u8, section.regenerated_size);
    errdefer std.testing.allocator.free(literals);
    if (try Support.Codec.initHuffmanState(block, section)) |initialized_huffman| {
        var huffman = initialized_huffman;
        try Support.Codec.copyHuffmanLiterals(&huffman, &section, 0, literals);
    } else {
        var written: usize = 0;
        try Support.copyLiterals(block, section, 0, literals, &written, literals.len);
        try std.testing.expectEqual(literals.len, written);
    }
    var state = try Support.initState(&spec, section.sequence_count, try Support.Reader.init(block[spec.bitstream_offset..]), initial_offsets);
    var output_len = section.regenerated_size;
    while (state.remaining != 0) {
        const sequence = try Support.readGeneric(&state);
        output_len = try std.math.add(usize, output_len, sequence.match_len);
    }
    return .{ .frame = frame, .block = block, .section = section, .spec = spec, .literals = literals, .output_len = output_len };
}

fn fixtureReaderCases(comptime Support: type, prepared: *const Prepared(Support), coverage: *Coverage) !void {
    const bytes = prepared.block[prepared.spec.bitstream_offset..];
    try std.testing.expect((try compareEncoded(Support, &prepared.spec, prepared.section.sequence_count, bytes, coverage)) == null);
    const changed = try std.testing.allocator.dupe(u8, bytes);
    defer std.testing.allocator.free(changed);
    for (0..bytes.len * 8) |bit| {
        @memcpy(changed, bytes);
        changed[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
        _ = try compareEncoded(Support, &prepared.spec, prepared.section.sequence_count, changed, coverage);
        coverage.bit_mutations += 1;
    }
    // Test both physical ends: reverse streams consume the high end first,
    // whereas dropping the low end truncates their final sequence fields.
    for (0..bytes.len) |length| {
        _ = try compareEncoded(Support, &prepared.spec, prepared.section.sequence_count, bytes[0..length], coverage);
        _ = try compareEncoded(Support, &prepared.spec, prepared.section.sequence_count, bytes[bytes.len - length ..], coverage);
        coverage.truncations += 2;
    }
    const initialized = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(bytes), initial_offsets);
    for (0..initialized.reader.remaining_bits) |available| {
        var state = initialized;
        state.reader.remaining_bits = available;
        _ = try compareReaders(Support, state, coverage);
        coverage.truncations += 1;
    }
    inline for (.{ "ll_state", "ml_state", "of_state", "remaining" }) |field| {
        var state = initialized;
        @field(state, field) = switch (field[0]) {
            'l' => predefined.literal_symbols.len,
            'm' => predefined.match_symbols.len,
            'o' => prepared.spec.offset_fse.len,
            else => 0,
        };
        var expected = state;
        var actual = state;
        const err = (try compareRead(Support, &expected, &actual, coverage)) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(error.CorruptFrame, err);
    }
}

const Field = struct { value: usize, width: u8 };

/// Independent byte/bit writer for the small synthetic read-order fixtures.
fn emitBits(fields: []const Field) ![]u8 {
    var bit_count: usize = 1;
    for (fields) |field| bit_count += field.width;
    const bytes = try std.testing.allocator.alloc(u8, (bit_count + 7) / 8);
    @memset(bytes, 0);
    var position: usize = 0;
    var index = fields.len;
    while (index != 0) {
        index -= 1;
        const field = fields[index];
        for (0..field.width) |bit| {
            const value = if (bit >= @bitSizeOf(usize)) 0 else (field.value >> @intCast(bit)) & 1;
            bytes[position / 8] |= @as(u8, @intCast(value)) << @intCast(position % 8);
            position += 1;
        }
    }
    bytes[position / 8] |= @as(u8, 1) << @intCast(position % 8);
    return bytes;
}

fn syntheticSpec(comptime Support: type, base: u32, width: u8) Support.Codec.SequenceSpec {
    var spec: Support.Codec.SequenceSpec = .{
        .ll_mode = .predefined,
        .of_mode = .compressed,
        .ml_mode = .predefined,
        .literal_rle = null,
        .offset_rle = null,
        .match_rle = null,
        .bitstream_offset = 0,
    };
    spec.offset_fse.len = 1;
    spec.offset_fse.accuracy_log = 0;
    spec.offset_fse.entries[0] = .{ .base = base, .additional_bits = width, .next_state = 0, .state_bits = 0 };
    return spec;
}

fn syntheticState(comptime Support: type, spec: *const Support.Codec.SequenceSpec, bytes: []const u8, ll: usize, ml: usize, offsets: [3]usize) !Support.State {
    return .{ .spec = spec, .reader = try Support.Reader.init(bytes), .ll_state = ll, .ml_state = ml, .of_state = 0, .remaining = 1, .repeated_offsets = offsets };
}

fn symbolIndex(symbols: []const predefined.Symbol, base: u32) usize {
    for (symbols, 0..) |symbol, index| if (symbol.base == base) return index;
    @panic("missing predefined test symbol");
}

fn syntheticReaderCases(comptime Support: type, coverage: *Coverage) !void {
    const selectors = [_]struct { base: u32, width: u8, extra: usize }{
        .{ .base = 0, .width = 0, .extra = 0 },
        .{ .base = 1, .width = 1, .extra = 0 },
        .{ .base = 1, .width = 1, .extra = 1 },
        .{ .base = 2, .width = 1, .extra = 1 },
        .{ .base = 5, .width = 3, .extra = 7 },
        .{ .base = 0xffff_fffd, .width = 31, .extra = 0x7fff_ffff },
    };
    for (selectors) |selector| {
        const spec = syntheticSpec(Support, selector.base, selector.width);
        for ([_][3]usize{ .{ 1, 4, 8 }, .{ 0, 4, 8 }, .{ 1, 0, 8 }, .{ 1, 4, 0 }, .{ std.math.maxInt(usize), 4, 8 } }) |offsets| {
            for ([_]usize{ 0, 2, 11, 58 }) |ll| {
                const ml = symbolIndex(&predefined.match_symbols, 35);
                const fields = [_]Field{
                    .{ .value = selector.extra, .width = selector.width },
                    .{ .value = 1, .width = predefined.match_symbols[ml].additional_bits },
                    .{ .value = if (predefined.literal_symbols[ll].additional_bits == 0) 0 else 1, .width = predefined.literal_symbols[ll].additional_bits },
                };
                const bytes = try emitBits(&fields);
                defer std.testing.allocator.free(bytes);
                var expected = try syntheticState(Support, &spec, bytes, ll, ml, offsets);
                var actual = expected;
                _ = try compareRead(Support, &expected, &actual, coverage);
            }
        }
    }
    // A rep0-1 rejection after grouped extra reads must preserve the exact
    // committed reader progress. Padding keeps this on the >=64-bit path.
    const spec = syntheticSpec(Support, 1, 1);
    const fields = [_]Field{ .{ .value = 1, .width = 1 }, .{ .value = 0, .width = 64 } };
    const bytes = try emitBits(&fields);
    defer std.testing.allocator.free(bytes);
    var expected = try syntheticState(Support, &spec, bytes, 0, 0, initial_offsets);
    var actual = expected;
    try std.testing.expectEqual(@as(usize, 65), actual.reader.remaining_bits);
    const err = (try compareRead(Support, &expected, &actual, coverage)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(error.InvalidMatch, err);
    try std.testing.expectEqual(@as(usize, 64), actual.reader.remaining_bits);
}

fn expectFrame(expected: anytype, actual: @TypeOf(expected)) !void {
    // Compare defined metadata and active entries, never object padding or
    // unused Huffman/FSE slots that may still contain undefined bytes.
    try std.testing.expectEqual(expected.repeated_offsets, actual.repeated_offsets);
    try std.testing.expectEqual(expected.previous_huffman_tree == null, actual.previous_huffman_tree == null);
    if (expected.previous_huffman_tree) |tree| {
        const other = actual.previous_huffman_tree.?;
        try std.testing.expectEqual(tree.max_bit_count, other.max_bit_count);
        try std.testing.expectEqual(tree.symbol_count_minus_one, other.symbol_count_minus_one);
        const count = @as(usize, tree.symbol_count_minus_one) + 1;
        try std.testing.expectEqualSlices(@TypeOf(tree.nodes[0]), tree.nodes[0..count], other.nodes[0..count]);
    }
    try std.testing.expectEqual(expected.previous_tables == null, actual.previous_tables == null);
    if (expected.previous_tables) |tables| {
        const mapped = actual.previous_tables.?;
        try std.testing.expectEqual(tables.ll_mode, mapped.ll_mode);
        try std.testing.expectEqual(tables.of_mode, mapped.of_mode);
        try std.testing.expectEqual(tables.ml_mode, mapped.ml_mode);
        try std.testing.expectEqual(tables.literal_rle, mapped.literal_rle);
        try std.testing.expectEqual(tables.offset_rle, mapped.offset_rle);
        try std.testing.expectEqual(tables.match_rle, mapped.match_rle);
        inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |field| {
            const table = @field(tables, field);
            const other = @field(mapped, field);
            try std.testing.expectEqual(table.len, other.len);
            try std.testing.expectEqual(table.accuracy_log, other.accuracy_log);
            try std.testing.expectEqualSlices(predefined.Symbol, table.entries[0..table.len], other.entries[0..other.len]);
        }
    }
}

fn executeGeneric(comptime Support: type, block: []const u8, section: Support.Section, output: []u8, written: *usize, frame_start: usize, dictionary: []const u8, frame_state: *Support.FrameState, continuation: Support.Continuation, state: *Support.State) !void {
    var literal_offset: usize = 0;
    while (state.remaining != 0) {
        const sequence = try Support.readGeneric(state);
        try Support.copyLiterals(block, section, literal_offset, output, written, sequence.literal_len);
        literal_offset = try std.math.add(usize, literal_offset, sequence.literal_len);
        try Support.copyMatch(output, written, frame_start, dictionary, sequence.match_offset, sequence.match_len);
    }
    if (literal_offset > section.regenerated_size) return error.CorruptFrame;
    try Support.copyLiterals(block, section, literal_offset, output, written, section.regenerated_size - literal_offset);
    if (continuation.retainsState()) {
        // Keep the scalar oracle's historical unconditional snapshot. Retention
        // policy is checked independently against its completed block state.
        frame_state.previous_tables = Support.tables(state.spec);
        frame_state.repeated_offsets = state.repeated_offsets;
    }
}

const Executor = enum { raw_mixed, generic_block, raw_all_fse, medium };

fn executeActual(comptime Support: type, comptime executor: Executor, block: []const u8, section: Support.Section, output: []u8, written: *usize, frame_start: usize, dictionary: []const u8, frame_state: *Support.FrameState, continuation: Support.Continuation, state: *Support.State) !void {
    switch (executor) {
        .raw_mixed => try Support.execute(block, section, output, written, frame_start, dictionary, frame_state, continuation, state),
        .generic_block => try Support.executeBlock(block, section, output, written, frame_start, dictionary, frame_state, continuation, false),
        .raw_all_fse => try Support.executeRawAll(block, section, state.spec, output, written, frame_start, frame_state, continuation, state, false, false, false),
        .medium => try std.testing.expect(try Support.executeMedium(section, output, written, frame_start, frame_state, continuation, state)),
    }
}

fn compareExecutor(comptime Support: type, comptime executor: Executor, initialized: Support.State, block: []const u8, section: Support.Section, prefix: []const u8, frame_start: usize, dictionary: []const u8, limit: usize, continuation: Support.Continuation, frame_initial: Support.FrameState, expected_error: ?anyerror, coverage: *Coverage) !void {
    const expected_storage = try std.testing.allocator.alloc(u8, limit + 2);
    defer std.testing.allocator.free(expected_storage);
    const actual_storage = try std.testing.allocator.alloc(u8, limit + 2);
    defer std.testing.allocator.free(actual_storage);
    const sentinel_spec = syntheticSpec(Support, 85, 4);
    inline for (.{ true, false }) |retain_tables| {
        inline for (.{ false, true }) |seed_tables| {
            @memset(expected_storage, 0xa5);
            @memset(actual_storage, 0xa5);
            expected_storage[0] = 0xd3;
            expected_storage[limit + 1] = 0xd3;
            actual_storage[0] = 0xd3;
            actual_storage[limit + 1] = 0xd3;
            const expected_output = expected_storage[1 .. limit + 1];
            const actual_output = actual_storage[1 .. limit + 1];
            @memcpy(expected_output[0..prefix.len], prefix);
            @memcpy(actual_output[0..prefix.len], prefix);
            var expected_written = prefix.len;
            var actual_written = prefix.len;
            var expected_state = initialized;
            var actual_state = initialized;
            var initial_frame = frame_initial;
            try std.testing.expect(initial_frame.retain_sequence_tables);
            if (seed_tables) initial_frame.previous_tables = Support.tables(&sentinel_spec);
            var expected_frame = initial_frame;
            var actual_frame = initial_frame;
            // The true case uses the field's default, while the oracle always
            // retains tables on a successful continuing block.
            if (!retain_tables) actual_frame.retain_sequence_tables = false;
            const scalar = executeGeneric(Support, block, section, expected_output, &expected_written, frame_start, dictionary, &expected_frame, continuation, &expected_state);
            const raw_hits = Support.blockHits.*;
            const actual = executeActual(Support, executor, block, section, actual_output, &actual_written, frame_start, dictionary, &actual_frame, continuation, &actual_state);
            if (scalar) |_| {
                try actual;
                try std.testing.expect(expected_error == null);
                try std.testing.expectEqual(limit, expected_written);
                if (continuation.retainsState()) try std.testing.expect(expected_frame.previous_tables != null);
            } else |err| {
                try std.testing.expectError(err, actual);
                const required = expected_error orelse return err;
                try std.testing.expectEqual(required, err);
                try expectFrame(&initial_frame, &actual_frame);
                coverage.executor_errors += 1;
            }
            try std.testing.expectEqual(retain_tables, actual_frame.retain_sequence_tables);
            try std.testing.expectEqual(expected_written, actual_written);
            switch (executor) {
                .raw_mixed => try expectState(&expected_state, &actual_state),
                .generic_block => {
                    try std.testing.expectEqual(raw_hits, Support.blockHits.*);
                    coverage.generic_executor_pairs += 1;
                },
                .raw_all_fse, .medium => {
                    // Successful kernels consume the same reader and repcodes;
                    // their final FSE indices need not be normalized like the
                    // scalar reader's last sequence (which has no transition).
                    try expectReader(&expected_state, &actual_state);
                    coverage.direct_executor_pairs += 1;
                },
            }
            if (!retain_tables) {
                // Only table storage differs from the full scalar snapshot;
                // repcodes, Huffman state and all committed output agree.
                expected_frame.previous_tables = initial_frame.previous_tables;
            }
            try expectFrame(&expected_frame, &actual_frame);
            try std.testing.expectEqualSlices(u8, expected_storage, actual_storage);
            try std.testing.expectEqual(@as(u8, 0xd3), actual_storage[0]);
            try std.testing.expectEqual(@as(u8, 0xd3), actual_storage[limit + 1]);
            coverage.executor_pairs += 1;
        }
    }
}

fn compareKernelRetention(comptime Support: type, comptime executor: Executor, prepared: *const Prepared(Support), frame_initial: Support.FrameState, limit: usize, continuation: Support.Continuation, coverage: *Coverage) !void {
    const retained_storage = try std.testing.allocator.alloc(u8, limit + 2);
    defer std.testing.allocator.free(retained_storage);
    const discarded_storage = try std.testing.allocator.alloc(u8, limit + 2);
    defer std.testing.allocator.free(discarded_storage);
    const initialized = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(prepared.block[prepared.spec.bitstream_offset..]), initial_offsets);
    const sentinel_spec = syntheticSpec(Support, 85, 4);
    inline for (.{ false, true }) |seed_tables| {
        @memset(retained_storage, 0xa5);
        @memset(discarded_storage, 0xa5);
        retained_storage[0] = 0xd3;
        retained_storage[limit + 1] = 0xd3;
        discarded_storage[0] = 0xd3;
        discarded_storage[limit + 1] = 0xd3;
        var initial_frame = frame_initial;
        if (seed_tables) initial_frame.previous_tables = Support.tables(&sentinel_spec);
        var retained_frame = initial_frame;
        var discarded_frame = initial_frame;
        discarded_frame.retain_sequence_tables = false;
        var retained_state = initialized;
        var discarded_state = initialized;
        var retained_written: usize = 0;
        var discarded_written: usize = 0;
        // Error progress is an existing kernel contract. Compare the same
        // implementation across retention modes rather than a scalar failure.
        const retained = executeActual(Support, executor, prepared.block, prepared.section, retained_storage[1 .. limit + 1], &retained_written, 0, &.{}, &retained_frame, continuation, &retained_state);
        const discarded = executeActual(Support, executor, prepared.block, prepared.section, discarded_storage[1 .. limit + 1], &discarded_written, 0, &.{}, &discarded_frame, continuation, &discarded_state);
        if (retained) |_| {
            try discarded;
            try std.testing.expectEqual(prepared.output_len, limit);
            try std.testing.expectEqual(limit, retained_written);
        } else |err| {
            try std.testing.expectError(err, discarded);
            try std.testing.expectEqual(error.OutputTooSmall, err);
            try std.testing.expect(limit < prepared.output_len);
            try expectFrame(&initial_frame, &retained_frame);
            try expectFrame(&initial_frame, &discarded_frame);
            coverage.kernel_retention_errors += 1;
        }
        try std.testing.expect(retained_frame.retain_sequence_tables);
        try std.testing.expect(!discarded_frame.retain_sequence_tables);
        try std.testing.expectEqual(retained_written, discarded_written);
        try expectState(&retained_state, &discarded_state);
        retained_frame.previous_tables = initial_frame.previous_tables;
        try expectFrame(&retained_frame, &discarded_frame);
        try std.testing.expectEqualSlices(u8, retained_storage, discarded_storage);
        try std.testing.expectEqual(@as(u8, 0xd3), retained_storage[0]);
        try std.testing.expectEqual(@as(u8, 0xd3), retained_storage[limit + 1]);
        coverage.kernel_retention_pairs += 1;
    }
}

fn directExecutorCases(comptime Support: type, comptime executor: Executor, prepared: *const Prepared(Support), coverage: *Coverage) !void {
    try std.testing.expect(prepared.spec.ll_mode == .compressed and prepared.spec.of_mode == .compressed and prepared.spec.ml_mode == .compressed);
    switch (executor) {
        .raw_all_fse => try std.testing.expect(prepared.section.kind == .raw),
        .medium => {
            try std.testing.expect(prepared.section.kind == .compressed);
            try std.testing.expect(prepared.section.huffman_streams == .four);
            try std.testing.expect(prepared.section.regenerated_size <= 4096);
            try std.testing.expectEqual(@as(usize, 1834), prepared.section.sequence_count);
        },
        else => @compileError("direct kernel fixture expected"),
    }
    const initial_frame: Support.FrameState = .{ .repeated_offsets = initial_offsets, .previous_huffman_tree = prepared.section.huffman_tree };
    const initialized = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(prepared.block[prepared.spec.bitstream_offset..]), initial_offsets);
    try std.testing.expect(prepared.output_len > 7);
    inline for (.{ Support.Continuation.terminal, Support.Continuation.followed_by_block }) |continuation| {
        try compareExecutor(Support, executor, initialized, prepared.block, prepared.section, &.{}, 0, &.{}, prepared.output_len, continuation, initial_frame, null, coverage);
        for ([_]usize{ 0, 1, 7, prepared.output_len - 1, prepared.output_len }) |limit| {
            try compareKernelRetention(Support, executor, prepared, initial_frame, limit, continuation, coverage);
        }
    }
}

fn fixtureExecutorCases(comptime Support: type, prepared: *const Prepared(Support), coverage: *Coverage) !void {
    const initialized = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(prepared.block[prepared.spec.bitstream_offset..]), initial_offsets);
    const section = prepared.rawSection();
    const initial_frame: Support.FrameState = .{ .repeated_offsets = .{ 101, 103, 107 }, .previous_huffman_tree = prepared.section.huffman_tree };
    inline for (.{ Support.Continuation.terminal, Support.Continuation.followed_by_block }) |continuation| {
        try compareExecutor(Support, .raw_mixed, initialized, prepared.literals, section, &.{}, 0, &.{}, prepared.output_len, continuation, initial_frame, null, coverage);
    }
    // Every short output length covers literal and match admission boundaries
    // and verifies committed reader/sequence/repcodes on the failure path.
    for (0..prepared.output_len) |limit| {
        inline for (.{ Support.Continuation.terminal, Support.Continuation.followed_by_block }) |continuation| {
            try compareExecutor(Support, .raw_mixed, initialized, prepared.literals, section, &.{}, 0, &.{}, limit, continuation, initial_frame, error.OutputTooSmall, coverage);
        }
    }
    var prefix: [17]u8 = undefined;
    for (&prefix, 0..) |*byte, index| byte.* = @truncate(index * 19 + 7);
    try compareExecutor(Support, .raw_mixed, initialized, prepared.literals, section, &prefix, 0, &.{}, prefix.len + prepared.output_len, .followed_by_block, initial_frame, null, coverage);
    try compareExecutor(Support, .raw_mixed, initialized, prepared.literals, section, &prefix, prefix.len, "dictionary history", prefix.len + prepared.output_len, .terminal, initial_frame, null, coverage);
}

fn genericExecutorCases(comptime Support: type, prepared: *const Prepared(Support), coverage: *Coverage) !void {
    // The original Huffman fixture reaches the production generic loop: it is
    // neither raw-mixed nor all-FSE, and lies below the split policy threshold.
    try std.testing.expect(prepared.section.kind == .compressed);
    try std.testing.expect(prepared.section.huffman_tree != null);
    try std.testing.expect(!decode_policy.preferGenericSplit(prepared.section.regenerated_size, prepared.section.sequence_count));
    const initial_frame: Support.FrameState = .{ .repeated_offsets = initial_offsets, .previous_huffman_tree = prepared.section.huffman_tree };
    const initialized = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(prepared.block[prepared.spec.bitstream_offset..]), initial_offsets);
    inline for (.{ Support.Continuation.terminal, Support.Continuation.followed_by_block }) |continuation| {
        try compareExecutor(Support, .generic_block, initialized, prepared.block, prepared.section, &.{}, 0, &.{}, prepared.output_len, continuation, initial_frame, null, coverage);
        for (0..prepared.output_len) |limit| {
            try compareExecutor(Support, .generic_block, initialized, prepared.block, prepared.section, &.{}, 0, &.{}, limit, continuation, initial_frame, error.OutputTooSmall, coverage);
        }
    }
}

fn syntheticExecutorCases(comptime Support: type, coverage: *Coverage) !void {
    const cases = [_]struct {
        ll: usize,
        ml: usize,
        base: u32,
        width: u8,
        extra: usize,
        ll_extra: usize = 0,
        ml_extra: usize = 0,
        offsets: [3]usize = initial_offsets,
        prefix: []const u8,
        dictionary: []const u8 = "",
        frame_start: usize = 0,
        expected_error: ?anyerror = null,
    }{
        .{ .ll = 0, .ml = 0, .base = 0, .width = 0, .extra = 0, .prefix = "abcd" },
        .{ .ll = 0, .ml = 3, .base = 5, .width = 3, .extra = 0, .prefix = "", .dictionary = "ABCDE" },
        .{ .ll = 0, .ml = 3, .base = 5, .width = 3, .extra = 0, .prefix = "xxx", .dictionary = "ABCDE", .frame_start = 3 },
        .{ .ll = 2, .ml = 0, .base = 0, .width = 0, .extra = 0, .prefix = "" },
        .{ .ll = 11, .ml = symbolIndex(&predefined.match_symbols, 35), .base = 5, .width = 3, .extra = 7, .ll_extra = 1, .ml_extra = 1, .prefix = "" },
        .{ .ll = 0, .ml = 0, .base = 1, .width = 1, .extra = 1, .prefix = "abcd", .expected_error = error.InvalidMatch },
        .{ .ll = 0, .ml = 0, .base = 1, .width = 1, .extra = 1, .offsets = .{ 2, 4, 8 }, .prefix = "abcd" },
        .{ .ll = 2, .ml = 0, .base = 1, .width = 1, .extra = 0, .prefix = "abcd" },
        .{ .ll = 2, .ml = 0, .base = 1, .width = 1, .extra = 1, .prefix = "abcdefgh" },
        .{ .ll = 0, .ml = 0, .base = 0, .width = 0, .extra = 0, .offsets = .{ 1, 0, 8 }, .prefix = "abcd", .expected_error = error.InvalidMatch },
    };
    for (cases) |case| {
        const spec = syntheticSpec(Support, case.base, case.width);
        const ll = predefined.literal_symbols[case.ll];
        const ml = predefined.match_symbols[case.ml];
        const fields = [_]Field{ .{ .value = case.extra, .width = case.width }, .{ .value = case.ml_extra, .width = ml.additional_bits }, .{ .value = case.ll_extra, .width = ll.additional_bits } };
        const bytes = try emitBits(&fields);
        defer std.testing.allocator.free(bytes);
        const initialized = try syntheticState(Support, &spec, bytes, case.ll, case.ml, case.offsets);
        const literal_len = ll.base + case.ll_extra;
        const literals = try std.testing.allocator.alloc(u8, literal_len + 2);
        defer std.testing.allocator.free(literals);
        for (literals, 0..) |*byte, index| byte.* = @truncate(index * 13 + 41);
        const section: Support.Section = .{
            .kind = .raw,
            .size_format = 0,
            .regenerated_size = literals.len,
            .literal_payload_offset = 0,
            .huffman_stream_offset = 0,
            .huffman_streams = .none,
            .sequence_count = 1,
            .sequence_payload_offset = 0,
        };
        const limit = case.prefix.len + literals.len + ml.base + case.ml_extra;
        const initial_frame: Support.FrameState = .{ .repeated_offsets = .{ 101, 103, 107 } };
        inline for (.{ Support.Continuation.terminal, Support.Continuation.followed_by_block }) |continuation| {
            try compareExecutor(Support, .raw_mixed, initialized, literals, section, case.prefix, case.frame_start, case.dictionary, limit, continuation, initial_frame, case.expected_error, coverage);
        }
        if (case.expected_error == null) {
            try compareExecutor(Support, .raw_mixed, initialized, literals, section, case.prefix, case.frame_start, case.dictionary, limit - 1, .followed_by_block, initial_frame, error.OutputTooSmall, coverage);
        }
    }
}

fn publicAdmission(comptime Support: type, prepared: *const Prepared(Support), coverage: *Coverage) !void {
    // Preserve count + mode + table description + bitstream: the sequence
    // payload offset points past the sequence count in the parsed section.
    const tail = prepared.block[prepared.section.literal_payload_offset + prepared.section.compressed_size ..];
    const payload_len = 3 + prepared.literals.len + tail.len;
    const frame = try std.testing.allocator.alloc(u8, 12 + payload_len);
    defer std.testing.allocator.free(frame);
    @memcpy(frame[0..4], &[_]u8{ 0x28, 0xb5, 0x2f, 0xfd });
    frame[4] = 0xa0; // Single segment, four-byte content size, no checksum.
    std.mem.writeInt(u32, frame[5..][0..4], @intCast(prepared.output_len), .little);
    std.mem.writeInt(u24, frame[9..][0..3], @intCast(payload_len * 8 + 5), .little);
    frame[12] = 0x0c | (@as(u8, @intCast(prepared.literals.len & 15)) << 4);
    std.mem.writeInt(u16, frame[13..][0..2], @intCast(prepared.literals.len >> 4), .little);
    @memcpy(frame[15..][0..prepared.literals.len], prepared.literals);
    @memcpy(frame[15 + prepared.literals.len ..], tail);
    const expected = try std.testing.allocator.alloc(u8, prepared.output_len);
    defer std.testing.allocator.free(expected);
    const actual = try std.testing.allocator.alloc(u8, prepared.output_len);
    defer std.testing.allocator.free(actual);
    var state = try Support.initState(&prepared.spec, prepared.section.sequence_count, try Support.Reader.init(prepared.block[prepared.spec.bitstream_offset..]), initial_offsets);
    var frame_state: Support.FrameState = .{};
    var written: usize = 0;
    try executeGeneric(Support, prepared.literals, prepared.rawSection(), expected, &written, 0, &.{}, &frame_state, .terminal, &state);
    try std.testing.expectEqual(prepared.output_len, written);
    @memset(actual, 0xa5);
    Support.blockHits.* = 0;
    try std.testing.expectEqual(written, try Support.decodePublic(frame, actual));
    try std.testing.expectEqualSlices(u8, expected, actual);
    try std.testing.expect(Support.blockHits.* != 0);
    coverage.public_decodes += 1;
    var reusable = Support.Reusable.init(std.testing.allocator);
    defer reusable.deinit();
    for (0..2) |_| {
        @memset(actual, 0xa5);
        Support.blockHits.* = 0;
        try std.testing.expectEqual(written, try reusable.decodeIntoSlice(frame, actual));
        try std.testing.expectEqualSlices(u8, expected, actual);
        try std.testing.expect(Support.blockHits.* != 0);
        coverage.public_decodes += 1;
    }
}

pub fn check(comptime Support: type) !void {
    var coverage: Coverage = .{};
    var prepared = try prepare(Support, "../testdata/libzstd-numbered-json.frame.hex");
    defer prepared.deinit();
    try std.testing.expect(prepared.spec.ll_mode == .predefined and prepared.spec.of_mode == .compressed and prepared.spec.ml_mode == .predefined);
    try std.testing.expectEqual(@as(usize, 39), prepared.section.sequence_count);
    try fixtureReaderCases(Support, &prepared, &coverage);
    try syntheticReaderCases(Support, &coverage);
    try fixtureExecutorCases(Support, &prepared, &coverage);
    try genericExecutorCases(Support, &prepared, &coverage);
    var raw_all = try prepare(Support, "../testdata/libzstd-all-fse-raw.frame.hex");
    defer raw_all.deinit();
    try directExecutorCases(Support, .raw_all_fse, &raw_all, &coverage);
    var medium = try prepare(Support, "../testdata/libzstd-large-json-128k.frame.hex");
    defer medium.deinit();
    try directExecutorCases(Support, .medium, &medium, &coverage);
    try syntheticExecutorCases(Support, &coverage);
    try publicAdmission(Support, &prepared, &coverage);
    try std.testing.expect(coverage.grouped_candidates != 0);
    try std.testing.expect(coverage.generic_executor_pairs != 0);
    try std.testing.expectEqual(@as(usize, 16), coverage.direct_executor_pairs);
    try std.testing.expectEqual(@as(usize, 40), coverage.kernel_retention_pairs);
    try std.testing.expectEqual(@as(usize, 32), coverage.kernel_retention_errors);
    std.debug.print("raw_mixed sequence_pairs={d} reader_errors={d} init_errors={d} grouped={d} mutations={d} truncations={d} executor_pairs={d} executor_errors={d} generic_pairs={d} direct_pairs={d} retention_pairs={d} retention_errors={d} public_decodes={d}\n", .{
        coverage.sequence_pairs,         coverage.reader_errors,         coverage.initialization_errors,  coverage.grouped_candidates,
        coverage.bit_mutations,          coverage.truncations,           coverage.executor_pairs,         coverage.executor_errors,
        coverage.generic_executor_pairs, coverage.direct_executor_pairs, coverage.kernel_retention_pairs, coverage.kernel_retention_errors,
        coverage.public_decodes,
    });
}
