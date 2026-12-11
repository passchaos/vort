const std = @import("std");
const t = std.testing;
const a = t.allocator;
const budget = @import("../decode/budget.zig");

const Output = enum { copy, borrow };

fn expectProfile(profile: anytype, limit: ?usize, live: usize, peak: usize) !void {
    try t.expect(profile.available);
    try t.expectEqual(limit, profile.limit);
    try t.expectEqual(live, profile.live_requested_bytes);
    try t.expectEqual(peak, profile.peak_requested_bytes);
}

fn expectOwnedProfile(decoder: anytype, profile: anytype, limit: usize, live: usize, peak: usize) !void {
    try t.expectEqual(live, decoder.workingMemoryBytes());
    try t.expectEqual(peak, decoder.peakWorkingMemoryBytes());
    try expectProfile(profile, limit, live, peak);
}

fn expectNoAllocation(failing: *const t.FailingAllocator) !void {
    try t.expectEqual(@as(usize, 0), failing.allocations);
    try t.expectEqual(@as(usize, 0), failing.resize_index);
    try t.expect(!failing.has_induced_failure);
}

fn drain(comptime mode: Output, decoder: anytype, wire: []const u8, comptime plain: []const u8) !void {
    var read: usize = 0;
    var written: usize = 0;
    var output: [plain.len]u8 = undefined;
    while (decoder.snapshot().phase != .done) {
        const input = wire[read..@min(wire.len, read + 1)];
        const space = output[written..@min(output.len, written + 1)];
        const progress, const status = switch (mode) {
            .copy => blk: {
                const stepped = try decoder.step(input, space);
                break :blk .{ stepped.progress, stepped.status };
            },
            .borrow => blk: {
                const stepped = try decoder.stepBorrowed(input, space.len);
                try t.expectEqual(stepped.progress.output_written, stepped.output.len);
                try t.expect(stepped.output.len <= space.len);
                @memcpy(space[0..stepped.output.len], stepped.output);
                break :blk .{ stepped.progress, stepped.status };
            },
        };
        try t.expectEqualDeep(progress, decoder.snapshot().last_step_progress);
        read += progress.input_read;
        written += progress.output_written;
        try t.expect(status == .done or progress.input_read != 0 or progress.output_written != 0);
    }
    try decoder.finish();
    try t.expectEqual(wire.len, read);
    try t.expectEqual(output.len, written);
    try t.expectEqualStrings(plain, &output);
}

// Each case keeps its large decoder in a separate frame for WASI.
noinline fn borrowedLifecycle(comptime B: type, compressed: []const u8, stored: []const u8) !void {
    const Copy = B.IncrementalCopyStreamDecoder;
    var history: [5]u8 = undefined;
    var header: [Copy.embedded_compressed_header_capacity + 1]u8 = undefined;
    var profile: B.DecodeMemoryProfile = .{};
    var replacement: B.DecodeMemoryProfile = .{};
    var decoder = Copy.initWithOptions(&history, .{
        .expected_output_len = history.len,
        .compressed_header_scratch = &header,
        .decode = .{ .max_total_working_memory = 0, .memory_profile = &profile },
    });
    try drain(.copy, &decoder, compressed, "hello");
    try t.expectEqual(header.len, decoder.snapshot().compressed_header_capacity);
    try expectProfile(profile, 0, 0, 0);

    try decoder.nextFrame(.{ .expected_output_len = history.len });
    try t.expectEqual(&profile, decoder.options.decode.memory_profile.?);
    try drain(.borrow, &decoder, stored, "hello");
    try t.expectEqualStrings("hello", &history);
    try expectProfile(profile, 0, 0, 0);

    try decoder.nextFrame(.{
        .expected_output_len = history.len,
        .decode = .{ .max_total_working_memory = 17, .memory_profile = &replacement },
    });
    try drain(.borrow, &decoder, stored, "hello");
    try expectProfile(replacement, 0, 0, 0);

    decoder.reset();
    try drain(.copy, &decoder, stored, "hello");
    try expectProfile(replacement, 0, 0, 0);
    decoder.resetWithOptions(.{ .expected_output_len = history.len, .decode = .{ .max_total_working_memory = 0 } });
    try drain(.borrow, &decoder, stored, "hello");
    decoder.resetWithOptions(.{ .expected_output_len = history.len, .decode = .{ .memory_profile = &profile } });
    try drain(.copy, &decoder, stored, "hello");
    try expectProfile(profile, null, 0, 0);
}

noinline fn ownedPledged(comptime B: type, wire: []const u8, legacy: usize, total: usize, err: ?B.Error) !void {
    var profile: B.DecodeMemoryProfile = .{};
    var tracker = t.FailingAllocator.init(a, .{ .fail_index = if (err == null) 1 else 0 });
    var decoder = B.IncrementalStreamDecoder.initWithOptions(tracker.allocator(), .{
        .expected_output_len = 5,
        .max_working_memory = legacy,
        .decode = .{ .max_total_working_memory = total, .memory_profile = &profile },
    });
    defer decoder.deinit();
    try expectNoAllocation(&tracker);
    const limit = @min(legacy, total);
    if (err) |expected| {
        var output: [5]u8 = @splat(0xa5);
        try t.expectError(expected, decoder.step(wire, &output));
        try t.expectEqual(@as(B.Counter, 1), decoder.snapshot().total_compressed);
        try t.expectEqual(@as(?B.Counter, 1), decoder.snapshot().error_input_offset);
        try t.expectEqual(@as(?B.Counter, 0), decoder.snapshot().error_output_offset);
        try t.expectEqual(@as(usize, 0), decoder.snapshot().last_step_progress.output_written);
        try t.expectEqualSlices(u8, &([_]u8{0xa5} ** 5), &output);
        try expectOwnedProfile(&decoder, profile, limit, 0, 0);
        try t.expectEqual(@as(usize, 0), tracker.allocations);
        try t.expectEqual(expected == error.OutOfMemory, tracker.has_induced_failure);
        try t.expectError(expected, decoder.stepBorrowed(wire, output.len));
        try t.expectError(expected, decoder.finish());
    } else {
        try drain(.copy, &decoder, wire, "hello");
        try expectOwnedProfile(&decoder, profile, limit, 5, 5);
        try t.expectEqual(@as(usize, 1), tracker.allocations);
        try t.expectEqual(@as(usize, 5), tracker.allocated_bytes);

        decoder.reset();
        try drain(.borrow, &decoder, wire, "hello");
        try expectOwnedProfile(&decoder, profile, limit, 5, 5);
        try t.expectEqual(@as(usize, 1), tracker.allocations);
        try t.expect(!tracker.has_induced_failure);
    }
}

noinline fn ownedEmpty(comptime B: type, wire: []const u8) !void {
    var profile: B.DecodeMemoryProfile = .{};
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
    {
        var decoder = B.IncrementalStreamDecoder.initWithOptions(failing.allocator(), .{
            .decode = .{ .max_total_working_memory = 0, .memory_profile = &profile },
        });
        defer decoder.deinit();
        try drain(.copy, &decoder, wire, "");
        try expectOwnedProfile(&decoder, profile, 0, 0, 0);
        decoder.reset();
        try drain(.borrow, &decoder, wire, "");
        try expectOwnedProfile(&decoder, profile, 0, 0, 0);
    }
    try expectNoAllocation(&failing);
    try expectProfile(profile, 0, 0, 0);
}

noinline fn ownedFramePolicy(comptime B: type, wire: []const u8) !void {
    const Owned = B.IncrementalStreamDecoder;
    var profile: B.DecodeMemoryProfile = .{};
    var replacement: B.DecodeMemoryProfile = .{};
    var tracker = t.FailingAllocator.init(a, .{ .fail_index = 1 });
    {
        var decoder = Owned.initWithOptions(tracker.allocator(), .{
            .expected_output_len = 5,
            .max_working_memory = 9,
            .decode = .{ .max_total_working_memory = 8, .memory_profile = &profile },
        });
        defer decoder.deinit();
        try drain(.copy, &decoder, wire, "hello");
        try expectOwnedProfile(&decoder, profile, 8, 5, 5);
        const before = decoder.snapshot();
        const before_options = decoder.options;
        const before_profile = profile;
        for ([_]Owned.Options{
            .{ .decode = .{ .max_total_working_memory = 4, .memory_profile = &replacement } },
            .{ .max_working_memory = 4, .decode = .{ .memory_profile = &replacement } },
        }) |options| {
            try t.expectError(error.WorkingMemoryLimitExceeded, decoder.nextFrame(options));
            try t.expectEqualDeep(before, decoder.snapshot());
            try t.expectEqualDeep(before_options, decoder.options);
            try t.expectEqualDeep(before_profile, profile);
            try t.expectEqualDeep(B.DecodeMemoryProfile{}, replacement);
        }

        try decoder.nextFrame(.{
            .expected_output_len = 5,
            .max_working_memory = 7,
            .decode = .{ .max_total_working_memory = 6 },
        });
        try drain(.borrow, &decoder, wire, "hello");
        try expectOwnedProfile(&decoder, profile, 6, 5, 5);
        try decoder.nextFrame(.{
            .expected_output_len = 5,
            .max_working_memory = 23,
            .decode = .{ .max_total_working_memory = 19, .memory_profile = &replacement },
        });
        try t.expectEqual(@as(usize, 7), decoder.options.max_working_memory);
        try t.expectEqual(@as(?usize, 6), decoder.options.decode.max_total_working_memory);
        try expectProfile(profile, 6, 0, 5);
        try drain(.copy, &decoder, wire, "hello");
        try expectOwnedProfile(&decoder, replacement, 6, 5, 5);
        try t.expectEqual(@as(B.Counter, 3), decoder.snapshot().frame_count);
        try t.expectEqual(@as(usize, 1), tracker.allocations);
        try t.expectEqual(@as(usize, 0), tracker.deallocations);
        try t.expect(!tracker.has_induced_failure);
    }
    try expectProfile(replacement, 6, 0, 5);
    try t.expectEqual(@as(usize, 1), tracker.deallocations);
}

noinline fn ownedReset(comptime B: type, wire: []const u8, empty: []const u8) !void {
    var tracker = t.FailingAllocator.init(a, .{ .resize_fail_index = 0 });
    var profile: B.DecodeMemoryProfile = .{};
    var after_reset: B.DecodeMemoryProfile = .{};
    var decoder = B.IncrementalStreamDecoder.initWithOptions(tracker.allocator(), .{
        .decode = .{ .max_total_working_memory = 13, .memory_profile = &profile },
    });
    defer decoder.deinit();
    // Five bytes of compressed output and three stored bytes grow a five-byte
    // allocation to eight. Refusing remap keeps both buffers live at the peak.
    try drain(.copy, &decoder, wire, "hello!!!");
    try expectOwnedProfile(&decoder, profile, 13, 8, 13);
    try t.expectEqual(@as(usize, 2), tracker.allocations);

    decoder.reset();
    try t.expectEqual(@as(usize, 8), decoder.workingMemoryBytes());
    try t.expectEqual(@as(usize, 8), decoder.peakWorkingMemoryBytes());
    try expectProfile(profile, 13, 8, 13);
    try drain(.borrow, &decoder, wire, "hello!!!");
    try t.expectEqual(@as(usize, 2), tracker.allocations);

    try decoder.resetWithOptions(.{ .decode = .{ .max_total_working_memory = 0, .memory_profile = &after_reset } });
    try t.expectEqual(@as(usize, 0), decoder.workingMemoryBytes());
    try t.expectEqual(@as(usize, 0), decoder.peakWorkingMemoryBytes());
    try expectProfile(profile, 13, 0, 13);
    try t.expectEqual(tracker.allocated_bytes, tracker.freed_bytes);
    try drain(.copy, &decoder, empty, "");
    try expectOwnedProfile(&decoder, after_reset, 0, 0, 0);
    try t.expectEqual(@as(usize, 2), tracker.allocations);
}

fn expectDictionaryFailure(comptime B: type, decoder: anytype, err: B.Error) !void {
    const snap = decoder.snapshot();
    try t.expectEqual(@as(B.Counter, 0), snap.total_compressed);
    try t.expectEqual(@as(B.Counter, 0), snap.total_output);
    try t.expectEqual(@as(usize, 0), snap.last_step_progress.input_read);
    try t.expectEqual(@as(usize, 0), snap.last_step_progress.output_written);
    try t.expectEqual(@as(?B.Counter, 0), snap.error_input_offset);
    try t.expectEqual(@as(?B.Counter, 0), snap.error_output_offset);
    try t.expectEqualStrings(@errorName(err), decoder.diagnostics().last_error_name);
}

noinline fn invalidDictionaryCase(comptime B: type, comptime owned: bool, wire: []const u8, dictionary: B.SharedDictionary, err: B.Error) !void {
    const Decoder = if (owned) B.IncrementalStreamDecoder else B.IncrementalCopyStreamDecoder;
    var failing = t.FailingAllocator.init(a, .{ .fail_index = 0 });
    var profile: B.DecodeMemoryProfile = .{};
    var history: [5]u8 = @splat(0x9b);
    const invalid: Decoder.Options = .{
        .expected_output_len = 5,
        .decode = .{ .max_total_working_memory = 0, .memory_profile = &profile, .shared_dictionary = dictionary },
    };
    var decoder = Decoder.initWithOptions(if (owned) failing.allocator() else &history, invalid);
    defer if (owned) decoder.deinit();

    try t.expectError(err, decoder.finish());
    try expectDictionaryFailure(B, &decoder, err);
    decoder.reset();
    var output: [5]u8 = @splat(0xa5);
    try t.expectError(err, decoder.step(wire, &output));
    try expectDictionaryFailure(B, &decoder, err);
    try t.expectError(err, decoder.finish());
    try t.expectEqualSlices(u8, &([_]u8{0xa5} ** 5), &output);
    try t.expectEqualSlices(u8, &([_]u8{0x9b} ** 5), &history);
    try expectNoAllocation(&failing);

    const valid: Decoder.Options = .{ .expected_output_len = 5 };
    if (owned) {
        failing.fail_index = 1;
        try decoder.resetWithOptions(valid);
    } else {
        decoder.resetWithOptions(valid);
    }
    try drain(.copy, &decoder, wire, "hello");
    const before = decoder.snapshot();
    try t.expectError(err, decoder.nextFrame(invalid));
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqualDeep(valid, decoder.options);
    if (owned) {
        try t.expectError(err, decoder.resetWithOptions(invalid));
        try t.expectEqualDeep(before, decoder.snapshot());
        try t.expectEqualDeep(valid, decoder.options);
    }
    try t.expectEqualDeep(B.DecodeMemoryProfile{}, profile);
    try t.expectEqual(@as(usize, if (owned) 1 else 0), failing.allocations);
    try t.expectEqual(@as(usize, 0), failing.deallocations);
    try t.expect(!failing.has_induced_failure);
}

fn invalidDictionaryPrecedence(comptime B: type, wire: []const u8) !void {
    const too_many: [16][]const u8 = @splat("");
    const sentinel: [*]const u8 = @ptrFromInt(1);
    const overflowing = [_][]const u8{ sentinel[0..std.math.maxInt(usize)], sentinel[0..1] };
    const invalid = [_]B.SharedDictionary{
        .{ .raw_prefixes = &too_many },
        .{ .raw_prefixes = &overflowing },
    };
    for (invalid, [_]B.Error{ error.CorruptFrame, error.IntegerOverflow }) |dictionary, err| {
        try invalidDictionaryCase(B, false, wire, dictionary, err);
        try invalidDictionaryCase(B, true, wire, dictionary, err);
    }
}

noinline fn profileAliases(comptime B: type, comptime owned: bool, wire: []const u8) !void {
    const Decoder = if (owned) B.IncrementalStreamDecoder else B.IncrementalCopyStreamDecoder;
    const Profile = B.DecodeMemoryProfile;
    var history: [@max(5, @sizeOf(Profile))]u8 align(@alignOf(Profile)) = undefined;
    var profile: Profile = .{};
    const options: Decoder.Options = .{
        .expected_output_len = 5,
        .decode = .{ .max_total_working_memory = if (owned) 5 else 0, .memory_profile = &profile },
    };
    var decoder = Decoder.initWithOptions(if (owned) a else &history, options);
    defer if (owned) decoder.deinit();

    const profile_bytes = std.mem.asBytes(&profile);
    const initial = decoder.snapshot();
    const initial_profile = profile;
    var output: [5]u8 = @splat(0xa5);
    try t.expectError(error.InvalidBlockPlan, decoder.attachRawDictionary(profile_bytes));
    try t.expectError(error.InvalidBlockPlan, decoder.step(profile_bytes, &output));
    try t.expectError(error.InvalidBlockPlan, decoder.stepBorrowed(profile_bytes, output.len));
    try t.expectError(error.InvalidBlockPlan, decoder.step(wire, profile_bytes));
    try t.expectEqualDeep(initial, decoder.snapshot());
    try t.expectEqualDeep(initial_profile, profile);
    try t.expectEqualSlices(u8, &([_]u8{0xa5} ** 5), &output);

    try drain(.copy, &decoder, wire, "hello");
    const completed = decoder.snapshot();
    const completed_profile = profile;
    const raw_prefixes = [_][]const u8{profile_bytes};
    const reconfiguration = [_]Decoder.Options{
        .{ .compressed_header_scratch = profile_bytes }, // Inherits the observer.
        .{ .decode = .{ .shared_dictionary = .{ .raw_prefixes = &raw_prefixes } } },
        .{ .decode = .{ .memory_profile = @ptrCast(&decoder) } },
    } ++ if (owned)
        [_]Decoder.Options{}
    else
        [_]Decoder.Options{.{ .decode = .{ .memory_profile = @ptrCast(&history) } }};
    for (reconfiguration) |bad| {
        try t.expectError(error.InvalidBlockPlan, decoder.nextFrame(bad));
        try t.expectEqualDeep(completed, decoder.snapshot());
        try t.expectEqualDeep(options, decoder.options);
        try t.expectEqualDeep(completed_profile, profile);
    }
    if (owned) {
        var bad = options;
        bad.compressed_header_scratch = profile_bytes;
        try t.expectError(error.InvalidBlockPlan, decoder.resetWithOptions(bad));
        try t.expectEqualDeep(completed, decoder.snapshot());
        try t.expectEqualDeep(options, decoder.options);
        try t.expectEqualDeep(completed_profile, profile);
    }
    try decoder.nextFrame(.{ .expected_output_len = 5 });
    try drain(.borrow, &decoder, wire, "hello");
}

noinline fn borrowedHeaderAlias(comptime B: type, wire: []const u8) !void {
    const Copy = B.IncrementalCopyStreamDecoder;
    const Profile = B.DecodeMemoryProfile;
    const capacity = Copy.embedded_compressed_header_capacity + 1;
    var aliased: [capacity]u8 align(@alignOf(Profile)) = @splat(0xa5);
    const profile: *Profile = @ptrCast(&aliased);
    profile.* = .{};
    var history: [5]u8 = undefined;
    var decoder = Copy.initWithOptions(&history, .{
        .expected_output_len = history.len,
        .decode = .{ .max_total_working_memory = 0, .memory_profile = profile },
    });

    var read: usize = 0;
    while (read < wire.len and decoder.snapshot().retained_input_bytes == 0) {
        const step = try decoder.step(wire[read..][0..1], &.{});
        try t.expectEqual(@as(usize, 1), step.progress.input_read);
        try t.expectEqual(@as(usize, 0), step.progress.output_written);
        read += step.progress.input_read;
    }
    const before = decoder.snapshot();
    try t.expectEqual(.compressed_header, before.phase);
    try t.expect(before.retained_input_bytes != 0);
    const before_bytes = aliased;
    try t.expectError(error.InvalidBlockPlan, decoder.replaceCompressedHeaderScratch(&aliased));
    try t.expectEqualDeep(before, decoder.snapshot());
    try t.expectEqualSlices(u8, &before_bytes, &aliased);

    var disjoint: [capacity]u8 = undefined;
    try decoder.replaceCompressedHeaderScratch(&disjoint);
    try drain(.copy, &decoder, wire[read..], "hello");
    try expectProfile(profile.*, 0, 0, 0);
}

noinline fn inheritedProfile(comptime B: type, wire: []const u8) !void {
    var profile: B.DecodeMemoryProfile = .{};
    var replacement: B.DecodeMemoryProfile = .{};
    const outside_bytes = 3;
    const initial_live = budget.control_bytes + outside_bytes;
    const limit = initial_live + 5;
    var lease = try budget.Lease.init(a, limit, &profile, 0);
    defer lease.deinit();
    const allocator = lease.allocator();
    const outside = try allocator.alloc(u8, outside_bytes);
    defer allocator.free(outside);

    {
        var decoder = B.IncrementalStreamDecoder.initWithOptions(allocator, .{
            .expected_output_len = 5,
            .max_working_memory = 5,
            .decode = .{ .max_total_working_memory = limit, .memory_profile = &profile },
        });
        defer decoder.deinit();
        try drain(.copy, &decoder, wire, "hello");
        try t.expectEqual(@as(usize, 5), decoder.workingMemoryBytes());
        try expectProfile(profile, limit, limit, limit);
        const before = decoder.snapshot();
        try t.expectError(error.InvalidBlockPlan, decoder.nextFrame(.{ .decode = .{ .memory_profile = &replacement } }));
        try t.expectEqualDeep(before, decoder.snapshot());
        try t.expect(!replacement.available);
        try expectProfile(profile, limit, limit, limit);

        decoder.reset();
        try drain(.borrow, &decoder, wire, "hello");
        try expectProfile(profile, limit, limit, limit);
    }
    try expectProfile(profile, limit, initial_live, limit);
    try t.expectEqual(lease.snapshot().live_requested_bytes, profile.live_requested_bytes);
}

pub fn contracts(comptime B: type) !void {
    const wire = try B.IncrementalTestSupport.encodeStored(a, "hello");
    defer a.free(wire);
    const compressed = try B.IncrementalTestSupport.encodeCompressedHello(a);
    defer a.free(compressed);
    const growing = try B.IncrementalTestSupport.encodeCompressedHelloThenStored(a, "!!!");
    defer a.free(growing);
    const empty = try B.IncrementalTestSupport.encodeStored(a, "");
    defer a.free(empty);

    try borrowedLifecycle(B, compressed, wire);
    try ownedPledged(B, wire, 9, 5, null);
    try ownedPledged(B, wire, 5, 9, null);
    try ownedPledged(B, wire, 9, 4, error.WorkingMemoryLimitExceeded);
    try ownedPledged(B, wire, 4, 9, error.WorkingMemoryLimitExceeded);
    try ownedPledged(B, wire, 9, 5, error.OutOfMemory);
    try ownedFramePolicy(B, wire);
    try ownedEmpty(B, empty);
    try ownedReset(B, growing, empty);
    try profileAliases(B, false, wire);
    try profileAliases(B, true, wire);
    try borrowedHeaderAlias(B, compressed);
    try inheritedProfile(B, wire);
    try invalidDictionaryPrecedence(B, wire);
}
