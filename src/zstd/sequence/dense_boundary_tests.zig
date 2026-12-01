//! Compact dense-boundary contracts against the extracted legacy executor.
//! Only defined cursor fields, table entries and Huffman nodes are compared;
//! padding and unused entropy-table storage are deliberately never inspected.
const std = @import("std");

const initial_offsets = [3]usize{ 1, 4, 8 };
const Mode = enum { frame, prepared };
const Required = enum { any, success, output_too_small, corrupt_frame, invalid_match };
const Committed = struct { tail: []const u8, offsets: ?[3]usize = null, label: []const u8 = "frame invalid-start" };

fn outcomeName(outcome: anyerror!bool) []const u8 {
    if (outcome) |admitted| return if (admitted) "success:true" else "success:false" else |err| return @errorName(err);
}

fn reportFailure(stage: []const u8, mode: Mode, required: Required, label: []const u8, frame_start: usize, limit: usize, allow_wildcopy: bool, continuation: anytype, initial: anytype, expected: @TypeOf(initial), actual: @TypeOf(initial), expected_written: usize, actual_written: usize, reference: anyerror!bool, candidate: anyerror!bool) void {
    std.debug.print("dense_boundary_failure stage={s} label={s} mode={s} required={s} frame_start={d} limit={d} allow={any} continuation={s} reference={s} candidate={s}\n", .{
        stage, label, @tagName(mode), @tagName(required), frame_start, limit, allow_wildcopy, @tagName(continuation), outcomeName(reference), outcomeName(candidate),
    });
    std.debug.print("dense_boundary_failure initial_bits={d} initial_reps={any} reference_bits={d} reference_reps={any} reference_written={d} candidate_bits={d} candidate_reps={any} candidate_written={d}\n", .{
        initial.reader.remaining_bits, initial.repeated_offsets, expected.reader.remaining_bits, expected.repeated_offsets, expected_written, actual.reader.remaining_bits, actual.repeated_offsets, actual_written,
    });
    std.debug.dumpCurrentStackTrace(.{});
}

const Coverage = struct {
    fixtures: usize = 0,
    ineligible_fixtures: usize = 0,
    frame_pairs: usize = 0,
    prepared_pairs: usize = 0,
    successes: usize = 0,
    declines: usize = 0,
    errors: usize = 0,
    initialization_errors: usize = 0,
    fse_mutations: usize = 0,
    fse_truncations: usize = 0,
    huffman_mutations: usize = 0,
    huffman_truncations: usize = 0,
    alias_pairs: usize = 0,
    alias_successes: usize = 0,
    alias_errors: usize = 0,
};

fn expectTables(expected: anytype, actual: @TypeOf(expected)) !void {
    try std.testing.expectEqual(expected.ll_mode, actual.ll_mode);
    try std.testing.expectEqual(expected.of_mode, actual.of_mode);
    try std.testing.expectEqual(expected.ml_mode, actual.ml_mode);
    try std.testing.expectEqual(expected.literal_rle, actual.literal_rle);
    try std.testing.expectEqual(expected.offset_rle, actual.offset_rle);
    try std.testing.expectEqual(expected.match_rle, actual.match_rle);
    inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |field| {
        const a = @field(expected, field);
        const b = @field(actual, field);
        try std.testing.expectEqual(a.len, b.len);
        try std.testing.expectEqual(a.accuracy_log, b.accuracy_log);
        try std.testing.expectEqualSlices(@TypeOf(a.entries[0]), a.entries[0..a.len], b.entries[0..b.len]);
    }
}

fn expectState(expected: anytype, actual: @TypeOf(expected)) !void {
    // Input/output alias cases parse an independent spec in each backing, so
    // compare its defined values rather than requiring pointer identity.
    try expectTables(expected.spec, actual.spec);
    try std.testing.expectEqual(expected.spec.bitstream_offset, actual.spec.bitstream_offset);
    try std.testing.expectEqual(expected.reader.remaining_bits, actual.reader.remaining_bits);
    try std.testing.expectEqualSlices(u8, expected.reader.bytes, actual.reader.bytes);
    try std.testing.expectEqual(expected.remaining, actual.remaining);
    try std.testing.expectEqual(expected.ll_state, actual.ll_state);
    try std.testing.expectEqual(expected.ml_state, actual.ml_state);
    try std.testing.expectEqual(expected.of_state, actual.of_state);
    try std.testing.expectEqual(expected.repeated_offsets, actual.repeated_offsets);
}

fn expectFrame(expected: anytype, actual: @TypeOf(expected)) !void {
    try std.testing.expectEqual(expected.repeated_offsets, actual.repeated_offsets);
    try std.testing.expectEqual(expected.retain_sequence_tables, actual.retain_sequence_tables);
    try std.testing.expectEqual(expected.previous_tables == null, actual.previous_tables == null);
    if (expected.previous_tables) |tables| {
        const other = actual.previous_tables.?;
        try expectTables(&tables, &other);
    }
    try std.testing.expectEqual(expected.previous_huffman_tree == null, actual.previous_huffman_tree == null);
    if (expected.previous_huffman_tree) |tree| {
        const other = actual.previous_huffman_tree.?;
        try std.testing.expectEqual(tree.max_bit_count, other.max_bit_count);
        try std.testing.expectEqual(tree.symbol_count_minus_one, other.symbol_count_minus_one);
        const count = @as(usize, tree.symbol_count_minus_one) + 1;
        try std.testing.expectEqualSlices(@TypeOf(tree.nodes[0]), tree.nodes[0..count], other.nodes[0..count]);
    }
}

fn initialFrame(comptime Support: type, section: Support.Core.Section) Support.Core.FrameState {
    return .{
        .repeated_offsets = .{ 41, 43, 47 },
        .previous_huffman_tree = section.huffman_tree,
        .previous_tables = .{
            .ll_mode = .rle,
            .of_mode = .rle,
            .ml_mode = .rle,
            .literal_rle = .{ .base = 17, .additional_bits = 0, .next_state = 0, .state_bits = 0 },
            .offset_rle = .{ .base = 19, .additional_bits = 0, .next_state = 0, .state_bits = 0 },
            .match_rle = .{ .base = 23, .additional_bits = 0, .next_state = 0, .state_bits = 0 },
        },
    };
}

fn Fixture(comptime Support: type) type {
    return struct {
        frame: []u8,
        block: []const u8,
        section: Support.Core.Section,
        spec: Support.Core.Spec,
        output_len: usize,

        fn deinit(self: @This()) void {
            std.testing.allocator.free(self.frame);
        }
    };
}

fn loadFixture(comptime Support: type, comptime path: []const u8) !Fixture(Support) {
    var tokens = std.mem.tokenizeAny(u8, @embedFile(path), " \r\n\t");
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
    var frame_state: Support.Core.FrameState = .{};
    const section = try Support.Codec.parseLiterals(block, &frame_state);
    var offset = section.sequence_payload_offset;
    const spec = try Support.Codec.parseSequenceModes(block, &offset, section.sequence_count);
    var state = try Support.initState(&spec, section.sequence_count, try Support.Core.Reader.init(block[spec.bitstream_offset..]), initial_offsets);
    var output_len = section.regenerated_size;
    while (state.remaining != 0) {
        const sequence = try Support.Codec.readSequence(&state);
        output_len = try std.math.add(usize, output_len, sequence.match_len);
    }
    return .{ .frame = frame, .block = block, .section = section, .spec = spec, .output_len = output_len };
}

fn eligible(comptime Support: type, fixture: *const Fixture(Support)) bool {
    return fixture.section.huffman_streams == .four and
        fixture.section.regenerated_size <= Support.Core.capacity and
        fixture.spec.ll_mode == .compressed and fixture.spec.of_mode == .compressed and fixture.spec.ml_mode == .compressed;
}

fn candidatePrepared(comptime Support: type, literals: *const [Support.Core.capacity + 16]u8, regenerated_size: usize, output: []u8, written: *usize, frame_start: usize, frame_state: *Support.Core.FrameState, continuation: Support.Core.Continuation, state: *Support.Core.State, comptime allow_wildcopy: bool) !void {
    if (frame_start > written.*) return error.CorruptFrame;
    var cursor: Support.Cursor = .{
        .reader = state.reader,
        .remaining = state.remaining,
        .ll_state = state.ll_state,
        .ml_state = state.ml_state,
        .of_state = state.of_state,
        .output_cursor = written.*,
    };
    // Match the root boundary: output progress always publishes, whereas the
    // reader/FSE cursor publishes only on success. Repcodes advance directly
    // through their original array and can change before an error is raised.
    defer written.* = cursor.output_cursor;
    try Support.executePrepared(Support.Core, state.spec, literals, regenerated_size, output, frame_start, &cursor, &state.repeated_offsets, allow_wildcopy, false);
    state.reader = cursor.reader;
    state.remaining = cursor.remaining;
    state.ll_state = cursor.ll_state;
    state.ml_state = cursor.ml_state;
    state.of_state = cursor.of_state;
    if (continuation.retainsState()) frame_state.repeated_offsets = state.repeated_offsets;
}

fn executeReference(comptime Support: type, comptime mode: Mode, section: Support.Core.Section, literals: ?*const [Support.Core.capacity + 16]u8, output: []u8, written: *usize, frame_start: usize, frame_state: *Support.Core.FrameState, continuation: Support.Core.Continuation, state: *Support.Core.State, comptime allow_wildcopy: bool) !bool {
    if (mode == .frame) return Support.reference(Support.Core, section, output, written, frame_start, frame_state, continuation, state, allow_wildcopy, false);
    // referencePrepared receives the same precondition already proved by the
    // complete reference/candidate wrappers before their prepared loops run.
    if (frame_start > written.*) return error.CorruptFrame;
    try Support.referencePrepared(Support.Core, literals.?, section.regenerated_size, output, written, frame_start, frame_state, continuation, state, allow_wildcopy, false);
    return true;
}

fn executeCandidate(comptime Support: type, comptime mode: Mode, section: Support.Core.Section, literals: ?*const [Support.Core.capacity + 16]u8, output: []u8, written: *usize, frame_start: usize, frame_state: *Support.Core.FrameState, continuation: Support.Core.Continuation, state: *Support.Core.State, comptime allow_wildcopy: bool) !bool {
    if (mode == .frame) return Support.candidate(section, output, written, frame_start, frame_state, continuation, state, allow_wildcopy);
    try candidatePrepared(Support, literals.?, section.regenerated_size, output, written, frame_start, frame_state, continuation, state, allow_wildcopy);
    return true;
}

fn compareCase(comptime Support: type, comptime mode: Mode, section: Support.Core.Section, literals: ?*const [Support.Core.capacity + 16]u8, initialized: Support.Core.State, prefix: []const u8, frame_start: usize, limit: usize, continuation: Support.Core.Continuation, comptime allow_wildcopy: bool, required: Required, committed: ?Committed, coverage: *Coverage) !void {
    const expected_storage = try std.testing.allocator.alloc(u8, limit + 32);
    defer std.testing.allocator.free(expected_storage);
    const actual_storage = try std.testing.allocator.alloc(u8, limit + 32);
    defer std.testing.allocator.free(actual_storage);
    @memset(expected_storage, 0xd3);
    @memset(actual_storage, 0xd3);
    const expected_output = expected_storage[16..][0..limit];
    const actual_output = actual_storage[16..][0..limit];
    @memset(expected_output, 0xa5);
    @memset(actual_output, 0xa5);
    @memcpy(expected_output[0..prefix.len], prefix);
    @memcpy(actual_output[0..prefix.len], prefix);
    var expected_written = prefix.len;
    var actual_written = prefix.len;
    var expected_state = initialized;
    var actual_state = initialized;
    const frame_initial = initialFrame(Support, section);
    var expected_frame = frame_initial;
    var actual_frame = frame_initial;
    const reference = executeReference(Support, mode, section, literals, expected_output, &expected_written, frame_start, &expected_frame, continuation, &expected_state, allow_wildcopy);
    const candidate = executeCandidate(Support, mode, section, literals, actual_output, &actual_written, frame_start, &actual_frame, continuation, &actual_state, allow_wildcopy);
    const label = if (committed) |progress| progress.label else if (required == .any) "frame mutation-or-repcodes" else "frame output-boundary";
    var failure_stage: []const u8 = "reference-candidate outcome mismatch";
    errdefer reportFailure(failure_stage, mode, required, label, frame_start, limit, allow_wildcopy, continuation, &initialized, &expected_state, &actual_state, expected_written, actual_written, reference, candidate);
    if (reference) |admitted| {
        try std.testing.expectEqual(admitted, try candidate);
        failure_stage = "required classification";
        try std.testing.expect(required == .any or required == .success);
        failure_stage = "defined progress or output";
        if (admitted) {
            if (required == .success) try std.testing.expectEqual(limit, expected_written);
            try std.testing.expectEqual(@as(usize, 0), expected_state.remaining);
            var committed_frame = frame_initial;
            if (continuation.retainsState()) committed_frame.repeated_offsets = expected_state.repeated_offsets;
            try expectFrame(&committed_frame, &expected_frame);
            coverage.successes += 1;
        } else {
            try std.testing.expect(required == .any);
            try expectState(&initialized, &expected_state);
            try expectFrame(&frame_initial, &expected_frame);
            try std.testing.expectEqual(prefix.len, expected_written);
            coverage.declines += 1;
        }
    } else |err| {
        try std.testing.expectError(err, candidate);
        failure_stage = "required classification";
        switch (required) {
            .any => {},
            .success => return err,
            .output_too_small => try std.testing.expectEqual(error.OutputTooSmall, err),
            .corrupt_frame => try std.testing.expectEqual(error.CorruptFrame, err),
            .invalid_match => try std.testing.expectEqual(error.InvalidMatch, err),
        }
        failure_stage = "defined progress or output";
        // Preserve the legacy partial-output/repcodes contract, without forcing
        // zero FSE indices or reading unused entropy state on an error.
        var uncommitted = initialized;
        uncommitted.repeated_offsets = expected_state.repeated_offsets;
        try expectState(&uncommitted, &expected_state);
        try expectFrame(&frame_initial, &expected_frame);
        coverage.errors += 1;
    }
    try std.testing.expectEqual(expected_written, actual_written);
    try expectState(&expected_state, &actual_state);
    try expectFrame(&expected_frame, &actual_frame);
    try std.testing.expectEqualSlices(u8, expected_storage, actual_storage);
    try std.testing.expectEqualSlices(u8, prefix, actual_output[0..prefix.len]);
    try std.testing.expect(std.mem.allEqual(u8, actual_storage[0..16], 0xd3));
    try std.testing.expect(std.mem.allEqual(u8, actual_storage[16 + limit ..], 0xd3));
    if (committed) |progress| {
        try std.testing.expectEqual(prefix.len + progress.tail.len, actual_written);
        try std.testing.expectEqualSlices(u8, progress.tail, actual_output[prefix.len..actual_written]);
        if (progress.offsets) |offsets| try std.testing.expectEqual(offsets, actual_state.repeated_offsets);
    }
    switch (mode) {
        .frame => coverage.frame_pairs += 1,
        .prepared => coverage.prepared_pairs += 1,
    }
}

fn mutationCases(comptime Support: type, fixture: *const Fixture(Support), section: Support.Core.Section, initialized: Support.Core.State, coverage: *Coverage) !void {
    const prefix = "dense prefix data";
    inline for (.{ false, true }) |allow_wildcopy| {
        inline for (.{ Support.Core.Continuation.terminal, Support.Core.Continuation.followed_by_block }) |continuation| {
            try compareCase(Support, .frame, section, null, initialized, prefix, prefix.len, prefix.len + fixture.output_len, continuation, allow_wildcopy, .any, null, coverage);
        }
    }
}

fn fixtureCases(comptime Support: type, fixture: *const Fixture(Support), coverage: *Coverage) !void {
    try std.testing.expect(eligible(Support, fixture));
    try std.testing.expect(fixture.output_len > 7);
    const initialized = try Support.initState(&fixture.spec, fixture.section.sequence_count, try Support.Core.Reader.init(fixture.block[fixture.spec.bitstream_offset..]), initial_offsets);
    inline for (.{ false, true }) |allow_wildcopy| {
        inline for (.{ Support.Core.Continuation.terminal, Support.Core.Continuation.followed_by_block }) |continuation| {
            for ([_][]const u8{ "", "dense prefix data" }) |prefix| {
                for ([_]usize{ 0, prefix.len }) |frame_start| {
                    for ([_]usize{ 0, 1, 7, fixture.output_len - 1, fixture.output_len }) |headroom| {
                        const required: Required = if (headroom == fixture.output_len) .success else .output_too_small;
                        try compareCase(Support, .frame, fixture.section, null, initialized, prefix, frame_start, prefix.len + headroom, continuation, allow_wildcopy, required, null, coverage);
                    }
                }
            }
            try compareCase(Support, .frame, fixture.section, null, initialized, "abc", 4, 3 + fixture.output_len, continuation, allow_wildcopy, .corrupt_frame, .{ .tail = "" }, coverage);
            for ([_][3]usize{ .{ 0, 0, 0 }, .{ 0, 4, 8 }, .{ 1, 0, 8 }, .{ 1, 4, 0 } }) |offsets| {
                var changed = initialized;
                changed.repeated_offsets = offsets;
                try compareCase(Support, .frame, fixture.section, null, changed, "", 0, fixture.output_len, continuation, allow_wildcopy, .any, null, coverage);
            }
        }
    }
    const bytes = fixture.block[fixture.spec.bitstream_offset..];
    try std.testing.expect(bytes.len > 1 and initialized.reader.remaining_bits > 1);
    const changed_bytes = try std.testing.allocator.dupe(u8, bytes);
    defer std.testing.allocator.free(changed_bytes);
    for ([_]usize{ 0, bytes.len - 1 }) |index| {
        for ([_]u8{ 1, 0x80 }) |mask| {
            @memcpy(changed_bytes, bytes);
            changed_bytes[index] ^= mask;
            const reader = Support.Core.Reader.init(changed_bytes) catch {
                coverage.initialization_errors += 1;
                continue;
            };
            const changed = Support.initState(&fixture.spec, fixture.section.sequence_count, reader, initial_offsets) catch {
                coverage.initialization_errors += 1;
                continue;
            };
            try mutationCases(Support, fixture, fixture.section, changed, coverage);
            coverage.fse_mutations += 1;
        }
    }
    // Bit truncations retain the admitted FSE states and test consumption at
    // the final sequence fields without depending on initialization failures.
    for ([_]usize{ 0, 1, initialized.reader.remaining_bits - 1 }) |remaining_bits| {
        var changed = initialized;
        changed.reader.remaining_bits = remaining_bits;
        try mutationCases(Support, fixture, fixture.section, changed, coverage);
        coverage.fse_truncations += 1;
    }
    for ([_]usize{ 0, 1, bytes.len - 1 }) |length| {
        for ([_][]const u8{ bytes[0..length], bytes[bytes.len - length ..] }) |truncated| {
            const reader = Support.Core.Reader.init(truncated) catch {
                coverage.initialization_errors += 1;
                continue;
            };
            const changed = Support.initState(&fixture.spec, fixture.section.sequence_count, reader, initial_offsets) catch {
                coverage.initialization_errors += 1;
                continue;
            };
            try mutationCases(Support, fixture, fixture.section, changed, coverage);
            coverage.fse_truncations += 1;
        }
    }
    const original_streams = fixture.section.huffman_streams.four;
    for (original_streams, 0..) |stream, stream_index| {
        try std.testing.expect(stream.len != 0);
        const changed_stream = try std.testing.allocator.dupe(u8, stream);
        defer std.testing.allocator.free(changed_stream);
        for ([_]usize{ 0, stream.len - 1 }) |index| {
            for ([_]u8{ 1, 0x80 }) |mask| {
                @memcpy(changed_stream, stream);
                changed_stream[index] ^= mask;
                var streams = original_streams;
                streams[stream_index] = changed_stream;
                var section = fixture.section;
                section.huffman_streams = .{ .four = streams };
                try mutationCases(Support, fixture, section, initialized, coverage);
                coverage.huffman_mutations += 1;
            }
        }
        for ([_][]const u8{ stream[0..0], stream[1..], stream[0 .. stream.len - 1] }) |truncated| {
            var streams = original_streams;
            streams[stream_index] = truncated;
            var section = fixture.section;
            section.huffman_streams = .{ .four = streams };
            try mutationCases(Support, fixture, section, initialized, coverage);
            coverage.huffman_truncations += 1;
        }
    }
    coverage.fixtures += 1;
}

fn ParsedBacking(comptime Support: type) type {
    return struct { section: Support.Core.Section, spec: Support.Core.Spec, sequence_bytes: []const u8 };
}

fn parseBacking(comptime Support: type, frame: []const u8) !ParsedBacking(Support) {
    const header = try Support.firstBlock(frame);
    const block = frame[header.payload_offset..][0..header.payload_len];
    var frame_state: Support.Core.FrameState = .{};
    const section = try Support.Codec.parseLiterals(block, &frame_state);
    var offset = section.sequence_payload_offset;
    const spec = try Support.Codec.parseSequenceModes(block, &offset, section.sequence_count);
    return .{ .section = section, .spec = spec, .sequence_bytes = block[spec.bitstream_offset..] };
}

fn aliasCases(comptime Support: type, fixture: *const Fixture(Support), coverage: *Coverage) !void {
    const plain = try std.testing.allocator.alloc(u8, fixture.output_len);
    defer std.testing.allocator.free(plain);
    var control_state = try Support.initState(&fixture.spec, fixture.section.sequence_count, try Support.Core.Reader.init(fixture.block[fixture.spec.bitstream_offset..]), initial_offsets);
    var control_frame = initialFrame(Support, fixture.section);
    var control_written: usize = 0;
    try std.testing.expect(try Support.reference(Support.Core, fixture.section, plain, &control_written, 0, &control_frame, .terminal, &control_state, false, false));
    try std.testing.expectEqual(plain.len, control_written);
    try std.testing.expect(fixture.output_len >= fixture.frame.len + 64);
    // The two overlap placements end the wire 0/64 bytes before the output
    // boundary. A third placement keeps wire and output fully disjoint.
    const wire_offsets = [_]usize{
        fixture.output_len - fixture.frame.len,
        fixture.output_len - fixture.frame.len - 64,
        fixture.output_len + 64,
    };
    inline for (.{ false, true }) |allow_wildcopy| {
        inline for (.{ Support.Core.Continuation.terminal, Support.Core.Continuation.followed_by_block }) |continuation| {
            for (wire_offsets) |wire_offset| {
                const backing_len = 16 + fixture.output_len + 64 + fixture.frame.len + 16;
                const expected_backing = try std.testing.allocator.alloc(u8, backing_len);
                defer std.testing.allocator.free(expected_backing);
                const actual_backing = try std.testing.allocator.alloc(u8, backing_len);
                defer std.testing.allocator.free(actual_backing);
                @memset(expected_backing, 0xa5);
                @memset(expected_backing[0..16], 0xd3);
                @memset(expected_backing[16 + fixture.output_len ..][0..16], 0xd3);
                @memset(expected_backing[backing_len - 16 ..], 0xd3);
                @memcpy(expected_backing[16 + wire_offset ..][0..fixture.frame.len], fixture.frame);
                @memcpy(actual_backing, expected_backing);
                // Parsing each clone gives its reader an independently borrowed
                // wire pointer. Spec, scratch, cursor and reps stay private and
                // disjoint; only the supported wire/output alias is exercised.
                const expected_parsed = try parseBacking(Support, expected_backing[16 + wire_offset ..][0..fixture.frame.len]);
                const actual_parsed = try parseBacking(Support, actual_backing[16 + wire_offset ..][0..fixture.frame.len]);
                const initialized = try Support.initState(&expected_parsed.spec, expected_parsed.section.sequence_count, try Support.Core.Reader.init(expected_parsed.sequence_bytes), initial_offsets);
                var expected_state = initialized;
                var actual_state = try Support.initState(&actual_parsed.spec, actual_parsed.section.sequence_count, try Support.Core.Reader.init(actual_parsed.sequence_bytes), initial_offsets);
                var expected_frame = initialFrame(Support, expected_parsed.section);
                var actual_frame = initialFrame(Support, actual_parsed.section);
                const frame_initial = expected_frame;
                var expected_written: usize = 0;
                var actual_written: usize = 0;
                const expected_output = expected_backing[16..][0..fixture.output_len];
                const actual_output = actual_backing[16..][0..fixture.output_len];
                const reference = Support.reference(Support.Core, expected_parsed.section, expected_output, &expected_written, 0, &expected_frame, continuation, &expected_state, allow_wildcopy, false);
                const candidate = Support.candidate(actual_parsed.section, actual_output, &actual_written, 0, &actual_frame, continuation, &actual_state, allow_wildcopy);
                var failure_stage: []const u8 = "reference-candidate outcome mismatch";
                errdefer {
                    std.debug.print("dense_boundary_alias wire_offset={d} wire_bytes={d} output_bytes={d}\n", .{ wire_offset, fixture.frame.len, fixture.output_len });
                    reportFailure(failure_stage, .frame, .any, "wire-output alias", 0, fixture.output_len, allow_wildcopy, continuation, &initialized, &expected_state, &actual_state, expected_written, actual_written, reference, candidate);
                }
                if (reference) |admitted| {
                    try std.testing.expect(admitted);
                    try std.testing.expect(try candidate);
                    failure_stage = "defined progress or plaintext";
                    try std.testing.expectEqual(plain.len, expected_written);
                    try std.testing.expectEqualSlices(u8, plain, expected_output);
                    try std.testing.expectEqualSlices(u8, plain, actual_output);
                    coverage.alias_successes += 1;
                } else |err| {
                    try std.testing.expectError(err, candidate);
                    failure_stage = "defined progress or output";
                    // In-place success is not assumed. Existing reference
                    // failures must preserve the same exact boundary progress.
                    var uncommitted = initialized;
                    uncommitted.repeated_offsets = expected_state.repeated_offsets;
                    try expectState(&uncommitted, &expected_state);
                    try expectFrame(&frame_initial, &expected_frame);
                    coverage.alias_errors += 1;
                }
                try std.testing.expectEqual(expected_written, actual_written);
                try expectState(&expected_state, &actual_state);
                try expectFrame(&expected_frame, &actual_frame);
                try std.testing.expectEqualSlices(u8, expected_backing, actual_backing);
                try std.testing.expect(std.mem.allEqual(u8, actual_backing[0..16], 0xd3));
                try std.testing.expect(std.mem.allEqual(u8, actual_backing[16 + fixture.output_len ..][0..16], 0xd3));
                try std.testing.expect(std.mem.allEqual(u8, actual_backing[backing_len - 16 ..], 0xd3));
                coverage.alias_pairs += 1;
            }
        }
    }
}

fn syntheticSpec(comptime Support: type, literal_base: u32) Support.Core.Spec {
    var spec: Support.Core.Spec = .{
        .ll_mode = .compressed,
        .of_mode = .compressed,
        .ml_mode = .compressed,
        .literal_rle = null,
        .offset_rle = null,
        .match_rle = null,
        .bitstream_offset = 0,
    };
    inline for (.{ "literal_fse", "offset_fse", "match_fse" }) |field| {
        const table = &@field(spec, field);
        table.len = 32;
        table.accuracy_log = 5;
        for (table.entries[0..32], 0..) |*entry, index| {
            entry.* = .{
                .base = if (comptime std.mem.eql(u8, field, "match_fse")) 3 else if (comptime std.mem.eql(u8, field, "literal_fse")) literal_base else 1,
                .additional_bits = 0,
                .next_state = @intCast(index),
                .state_bits = 0,
            };
        }
    }
    return spec;
}

fn preparedWitnesses(comptime Support: type, coverage: *Coverage) !void {
    const spec = syntheticSpec(Support, 1);
    const bytes = [_]u8{ 0, 0x80 };
    const initialized = try Support.initState(&spec, 1, try Support.Core.Reader.init(&bytes), initial_offsets);
    try std.testing.expectEqual(@as(usize, 0), initialized.reader.remaining_bits);
    try std.testing.expectEqual(@as(usize, 0), initialized.ll_state);
    try std.testing.expectEqual(@as(usize, 0), initialized.ml_state);
    try std.testing.expectEqual(@as(usize, 0), initialized.of_state);
    const zero_literal_spec = syntheticSpec(Support, 0);
    const rotation_offsets = [3]usize{ 1, 8, 16 };
    const rotation_initialized = try Support.initState(&zero_literal_spec, 1, try Support.Core.Reader.init(&bytes), rotation_offsets);
    try std.testing.expectEqual(@as(usize, 0), rotation_initialized.reader.remaining_bits);
    var literals: [Support.Core.capacity + 16]u8 = undefined;
    literals[0] = 'Z';
    @memset(literals[1..17], 0);
    const section: Support.Core.Section = .{
        .kind = .raw,
        .size_format = 0,
        .regenerated_size = 1,
        .literal_payload_offset = 0,
        .huffman_stream_offset = 0,
        .huffman_streams = .none,
        .sequence_count = 1,
        .sequence_payload_offset = 0,
    };
    inline for (.{ false, true }) |allow_wildcopy| {
        inline for (.{ Support.Core.Continuation.terminal, Support.Core.Continuation.followed_by_block }) |continuation| {
            var invalid_rep = initialized;
            const outside_offsets = [3]usize{ 8, 4, 16 };
            invalid_rep.repeated_offsets = outside_offsets;
            var nonempty_tail = invalid_rep;
            nonempty_tail.reader.remaining_bits = 1;
            // Use a positive offset beyond frame history to distinguish EOF
            // rejection from copy admission without relying on zero-rep errors.
            // Valid EOF publishes Z before InvalidMatch; bad EOF publishes none.
            try compareCase(Support, .prepared, section, &literals, nonempty_tail, "ab", 2, 6, continuation, allow_wildcopy, .corrupt_frame, .{ .tail = "", .offsets = outside_offsets, .label = "prepared LL1 rep0 bad EOF" }, coverage);
            try compareCase(Support, .prepared, section, &literals, invalid_rep, "ab", 2, 6, continuation, allow_wildcopy, .invalid_match, .{ .tail = "Z", .offsets = outside_offsets, .label = "prepared LL1 rep0 beyond history valid EOF" }, coverage);
            var rotation_bad_tail = rotation_initialized;
            rotation_bad_tail.reader.remaining_bits = 1;
            // LL=0 selects rep1 and swaps it with rep0 before history rejection.
            // EOF validation must precede both that rotation and output writes.
            try compareCase(Support, .prepared, section, &literals, rotation_bad_tail, "ab", 2, 6, continuation, allow_wildcopy, .corrupt_frame, .{ .tail = "", .offsets = rotation_offsets, .label = "prepared LL0 rep1 bad EOF" }, coverage);
            try compareCase(Support, .prepared, section, &literals, rotation_initialized, "ab", 2, 6, continuation, allow_wildcopy, .invalid_match, .{ .tail = "", .offsets = .{ 8, 1, 16 }, .label = "prepared LL0 rep1 beyond history valid EOF" }, coverage);
            // The valid literal publishes before match-output admission fails.
            try compareCase(Support, .prepared, section, &literals, initialized, "ab", 2, 3, continuation, allow_wildcopy, .output_too_small, .{ .tail = "Z", .offsets = initial_offsets, .label = "prepared literal admitted short output" }, coverage);
            try compareCase(Support, .prepared, section, &literals, initialized, "ab", 2, 6, continuation, allow_wildcopy, .success, .{ .tail = "ZZZZ", .offsets = initial_offsets, .label = "prepared valid full output" }, coverage);
            try compareCase(Support, .prepared, section, &literals, initialized, "ab", 3, 6, continuation, allow_wildcopy, .corrupt_frame, .{ .tail = "", .offsets = initial_offsets, .label = "prepared frame start beyond cursor" }, coverage);
        }
    }
}

pub fn check(comptime Support: type) !void {
    var coverage: Coverage = .{};
    var large = try loadFixture(Support, "../testdata/libzstd-large-json-128k.frame.hex");
    defer large.deinit();
    try std.testing.expectEqual(@as(usize, 1834), large.section.sequence_count);
    try fixtureCases(Support, &large, &coverage);
    try aliasCases(Support, &large, &coverage);
    var sparse = try loadFixture(Support, "../testdata/libzstd-dense-sparse-literals.frame.hex");
    defer sparse.deinit();
    if (eligible(Support, &sparse)) {
        try fixtureCases(Support, &sparse, &coverage);
        try aliasCases(Support, &sparse, &coverage);
    } else {
        coverage.ineligible_fixtures += 1;
    }
    try preparedWitnesses(Support, &coverage);
    try std.testing.expect(coverage.fixtures != 0);
    try std.testing.expect(coverage.frame_pairs != 0 and coverage.errors != 0 and coverage.successes != 0);
    try std.testing.expectEqual(@as(usize, 28), coverage.prepared_pairs);
    try std.testing.expect(coverage.fse_mutations != 0 and coverage.fse_truncations != 0);
    try std.testing.expect(coverage.huffman_mutations != 0 and coverage.huffman_truncations != 0);
    try std.testing.expectEqual(coverage.fixtures * 12, coverage.alias_pairs);
    try std.testing.expect(coverage.alias_successes != 0);
    std.debug.print("dense_boundary fixtures={d} ineligible={d} frame_pairs={d} prepared_pairs={d} successes={d} declines={d} errors={d} init_errors={d} fse_mutations={d} fse_truncations={d} huffman_mutations={d} huffman_truncations={d} alias_pairs={d} alias_successes={d} alias_errors={d}\n", .{
        coverage.fixtures,      coverage.ineligible_fixtures, coverage.frame_pairs,       coverage.prepared_pairs,
        coverage.successes,     coverage.declines,            coverage.errors,            coverage.initialization_errors,
        coverage.fse_mutations, coverage.fse_truncations,     coverage.huffman_mutations, coverage.huffman_truncations,
        coverage.alias_pairs,   coverage.alias_successes,     coverage.alias_errors,
    });
}
