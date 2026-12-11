//! Verify dictionary-backed sequence producer frames across streaming schedules.
const std = @import("std");
const zstd = @import("vort").zstd;
const Runtime = @import("libzstd_runtime.zig").Runtime;

const window_size = 1024;
const min_block_size = 256;
const max_block_size = 768;
const max_plain_size = 2 * window_size + 2 * max_block_size;
const max_dictionary_size = 2 * window_size + 256;
const max_block_count = 2 * window_size / min_block_size + 2;
const seed_count = 24;
const first_seed = 0x4c78_bef9_7a9d_35f1;
const seed_stride = 0x9e37_79b9_7f4a_7c15;

const Fixture = struct {
    const Plan = [2]zstd.ExternalSequence;

    plain: [max_plain_size]u8,
    preset: [max_dictionary_size]u8,
    plans: [max_block_count]Plan,
    plain_len: usize,
    preset_len: usize,
    block_size: usize,
    block_count: usize,
    checksum: bool,
    pledge_size: bool,

    fn init(seed: u64, row: usize) Fixture {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var fixture: Fixture = undefined;
        // Exercise the exact window boundary and non-aligned block boundaries.
        fixture.block_size = switch (row) {
            0 => 256,
            1 => 512,
            else => random.intRangeAtMost(usize, min_block_size, max_block_size),
        };
        fixture.checksum = row % 2 == 0;
        fixture.pledge_size = row % 4 < 2;
        const full_blocks = 2 * window_size / fixture.block_size + 1;
        const last_len = random.intRangeAtMost(usize, fixture.block_size / 2, fixture.block_size);
        fixture.block_count = full_blocks + 1;
        fixture.plain_len = full_blocks * fixture.block_size + last_len;
        fixture.preset_len = random.intRangeAtMost(usize, 2 * window_size, max_dictionary_size);

        const period = random.intRangeAtMost(usize, 13, 47);
        random.bytes(fixture.preset[0..period]);
        fixture.preset[0] = 0; // Raw content cannot begin with the trained dictionary magic.
        fixture.preset[1] = 255;
        for (fixture.preset[period..fixture.preset_len], period..) |*byte, index|
            byte.* = fixture.preset[index % period];

        for (fixture.plans[0..fixture.block_count], 0..) |*plan, block_index| {
            const start = block_index * fixture.block_size;
            const end = fixture.blockEnd(block_index);
            var literal_len = random.intRangeAtMost(usize, 0, 55);
            const tail_len = random.intRangeAtMost(usize, 0, 31);
            const from_dictionary = start + literal_len < window_size;
            const offset = if (from_dictionary) distance: {
                const source = random.intRangeAtMost(usize, 0, 256);
                break :distance fixture.preset_len - source + start + literal_len;
            } else if (block_index % 2 == 0) distance: {
                const back = random.intRangeAtMost(usize, 1, @min(start, window_size - literal_len));
                break :distance literal_len + back;
            } else distance: {
                const local_period = random.intRangeAtMost(usize, 4, 33);
                literal_len = @max(literal_len, local_period);
                break :distance local_period;
            };

            const match_start = start + literal_len;
            const match_end = end - tail_len;
            random.bytes(fixture.plain[start..match_start]);
            if (from_dictionary) {
                const source = fixture.preset_len - (offset - match_start);
                @memcpy(fixture.plain[match_start..match_end], fixture.preset[source..][0 .. match_end - match_start]);
            } else {
                for (match_start..match_end) |i| fixture.plain[i] = fixture.plain[i - offset];
            }
            random.bytes(fixture.plain[match_end..end]);
            plan.* = .{
                .{ .literal_len = literal_len, .match_len = match_end - match_start, .offset = offset },
                .{ .literal_len = tail_len },
            };
        }
        return fixture;
    }

    fn blockEnd(self: *const Fixture, index: usize) usize {
        return @min((index + 1) * self.block_size, self.plain_len);
    }

    fn dictionary(self: *const Fixture) zstd.NativeDictionary {
        return .initRawContent(self.preset[0..self.preset_len]);
    }
};

const Producer = struct {
    fixture: *const Fixture,
    failing: *std.testing.FailingAllocator,
    fault_block: ?usize,
    calls: usize = 0,
    covered: usize = 0,

    fn produce(context: ?*anyopaque, input: zstd.SequenceProducerInput, output: []zstd.ExternalSequence) ?usize {
        const self: *Producer = @ptrCast(@alignCast(context.?));
        const index = self.calls;
        self.calls += 1;
        const fixture = self.fixture;
        if (index >= fixture.block_count) return null;
        const start = index * fixture.block_size;
        const end = fixture.blockEnd(index);
        const preset = if (start < window_size) fixture.preset[0..fixture.preset_len] else "";
        if (self.covered != start or input.frame_offset != start or input.window_size != window_size or
            input.last != (index + 1 == fixture.block_count) or
            !std.mem.eql(u8, input.block, fixture.plain[start..end]) or
            !std.mem.eql(u8, input.history, fixture.plain[start -| window_size..start]) or
            !std.mem.eql(u8, input.dictionary, preset) or output.len < 2)
        {
            std.debug.print("callback block={d} expected_offset={d} offset={d} block_bytes={d} history_bytes={d} dictionary_bytes={d} window={d} last={}\n", .{
                index, start, input.frame_offset, input.block.len, input.history.len, input.dictionary.len, input.window_size, input.last,
            });
            return null;
        }
        self.covered = end;
        if (self.fault_block == index) {
            // Refuse physical allocation after the callback supplied its plan.
            self.failing.fail_index = self.failing.alloc_index;
            self.failing.resize_fail_index = self.failing.resize_index;
        }
        @memcpy(output[0..2], &fixture.plans[index]);
        return if (fixture.plans[index][1].literal_len == 0) 1 else 2;
    }
};

const Schedule = enum { bulk, fragmented, retry_middle, retry_final };

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: Runtime) !void {
    var callbacks: usize = 0;
    for (0..seed_count) |row| {
        const seed: u64 = first_seed +% (seed_stride *% @as(u64, @intCast(row)));
        const fixture = Fixture.init(seed, row);
        errdefer std.debug.print("sequence producer schedule row={d} seed=0x{x} block_size={d} input_bytes={d} dictionary_bytes={d} checksum={} pledge_size={}\n", .{
            row, seed, fixture.block_size, fixture.plain_len, fixture.preset_len, fixture.checksum, fixture.pledge_size,
        });

        const baseline = try encode(allocator, &fixture, seed, .bulk);
        defer allocator.free(baseline);
        try verifyBlocks(baseline, &fixture);
        try verifyDecoded(runtime, baseline, &fixture);
        var decoded: [max_plain_size]u8 = undefined;
        try std.testing.expectError(error.ReferenceDecodeFailed, runtime.decode(baseline, decoded[0..fixture.plain_len]));
        for ([_]Schedule{ .fragmented, .retry_middle, .retry_final }) |schedule| {
            const wire = try encode(allocator, &fixture, seed, schedule);
            defer allocator.free(wire);
            errdefer std.debug.print("sequence producer schedule={s}\n", .{@tagName(schedule)});
            try std.testing.expectEqualSlices(u8, baseline, wire);
            try verifyDecoded(runtime, wire, &fixture);
        }
        callbacks += 4 * fixture.block_count;
    }
    try out.print("case=dictionary_schedule_matrix seeds={d} schedules_per_seed=4 callbacks={d} physical_oom_retries={d} window_bytes={d} exact_wire=true decoded_by=libzstd\n", .{
        seed_count, callbacks, 2 * seed_count, window_size,
    });
    try out.flush();
}

fn encode(allocator: std.mem.Allocator, fixture: *const Fixture, seed: u64, schedule: Schedule) ![]u8 {
    var prng = std.Random.DefaultPrng.init(seed ^ 0x0f74_6477_88e1_2f4b);
    const random = prng.random();
    var failing = std.testing.FailingAllocator.init(allocator, .{});
    var producer: Producer = .{
        .fixture = fixture,
        .failing = &failing,
        .fault_block = switch (schedule) {
            .retry_middle => random.intRangeAtMost(usize, 1, fixture.block_count - 2),
            .retry_final => fixture.block_count - 1,
            else => null,
        },
    };
    const options: zstd.NativeFrameOptions = .{
        .block_size_max = fixture.block_size,
        .window_log = 10,
        .include_content_size = fixture.pledge_size,
        .content_checksum = fixture.checksum,
    };
    var encoder = if (fixture.pledge_size)
        try zstd.NativeIncrementalFrameEncoder.initExactSizeWithPresetDictionary(failing.allocator(), options, fixture.plain_len, fixture.dictionary())
    else
        try zstd.NativeIncrementalFrameEncoder.initWithPresetDictionary(failing.allocator(), options, fixture.dictionary());
    defer encoder.deinit();
    try encoder.setSequenceProducer(.{ .context = &producer, .produce = Producer.produce });

    var wire: std.ArrayList(u8) = .empty;
    errdefer wire.deinit(allocator);
    var output_buffer: [max_plain_size]u8 = undefined;
    var cursor: usize = 0;
    var offered_end: usize = 0;
    var finishing = false;
    var retried = false;
    var drain_failed_block = false;
    errdefer std.debug.print("schedule={s} input_consumed={d} wire_bytes={d} callbacks={d} fault_block={?} retried={}\n", .{
        @tagName(schedule), cursor, wire.items.len, producer.calls, producer.fault_block, retried,
    });

    while (true) {
        if (schedule == .fragmented) {
            if (cursor == offered_end and cursor < fixture.plain_len) {
                offered_end = @min(fixture.plain_len, cursor + random.intRangeAtMost(usize, 1, 97));
            } else if (cursor == fixture.plain_len and !finishing) {
                encoder.finish();
                finishing = true;
            }
        } else offered_end = fixture.plain_len;

        const input = fixture.plain[cursor..if (drain_failed_block) cursor else offered_end];
        const output = if (schedule == .fragmented or retried)
            output_buffer[0..random.intRangeAtMost(usize, 1, 19)]
        else
            &output_buffer;
        const outcome = if (schedule == .fragmented or (retried and input.len == 0))
            encoder.stepDetailed(input, output)
        else
            encoder.stepWithDirectiveDetailed(input, output, .end);
        const progress = switch (outcome) {
            .result => |result| result.progress,
            .failure => |failure| failure.progress,
        };
        try std.testing.expect(progress.input_read <= input.len);
        try std.testing.expect(progress.output_written <= output.len);
        cursor += progress.input_read;
        try wire.appendSlice(allocator, output[0..progress.output_written]);
        const snapshot = encoder.snapshot();
        try std.testing.expectEqual(cursor, snapshot.input_read);
        try std.testing.expectEqual(cursor, snapshot.frame_input);
        try std.testing.expectEqual(wire.items.len, snapshot.output_written);
        try std.testing.expectEqual(wire.items.len, snapshot.frame_output);

        switch (outcome) {
            .failure => |failure| {
                if (failure.err != error.OutOfMemory or retried or !failing.has_induced_failure) return failure.err;
                const fault_block = producer.fault_block orelse return error.UnexpectedAllocationFailure;
                try std.testing.expectEqual(fault_block + 1, producer.calls);
                try std.testing.expectEqual(fixture.blockEnd(fault_block), cursor);
                try std.testing.expectEqual(cursor, producer.covered);
                try std.testing.expectEqual(cursor - fault_block * fixture.block_size, snapshot.buffered_input);
                try std.testing.expectEqual(fault_block + 1 == fixture.block_count, snapshot.finishing);
                try std.testing.expectEqual(@as(usize, 0), snapshot.pending_output);
                try std.testing.expect(!snapshot.done);
                try std.testing.expect(progress.input_read != 0 and progress.output_written != 0);
                failing.fail_index = std.math.maxInt(usize);
                failing.resize_fail_index = std.math.maxInt(usize);
                retried = true;
                // Drain the retained non-final block before resubmitting the suffix.
                drain_failed_block = schedule == .retry_middle;
            },
            .result => |result| {
                switch (result.status) {
                    .done => {
                        try std.testing.expectEqual(fixture.plain_len, cursor);
                        try std.testing.expectEqual(fixture.plain_len, producer.covered);
                        try std.testing.expectEqual(fixture.block_count, producer.calls);
                        try std.testing.expectEqual(producer.fault_block != null, retried);
                        try std.testing.expectEqual(@as(usize, 0), snapshot.buffered_input);
                        try std.testing.expectEqual(@as(usize, 0), snapshot.pending_output);
                        try std.testing.expectEqual(@as(u64, 1), snapshot.frame_count);
                        try std.testing.expect(snapshot.done);
                        return wire.toOwnedSlice(allocator);
                    },
                    .need_input => {
                        if (drain_failed_block) {
                            try std.testing.expectEqual(@as(usize, 0), snapshot.buffered_input);
                            try std.testing.expectEqual(@as(usize, 0), snapshot.pending_output);
                            try std.testing.expectEqual(producer.fault_block.? + 1, producer.calls);
                            drain_failed_block = false;
                            continue;
                        }
                        try std.testing.expectEqual(offered_end, cursor);
                    },
                    .need_output => try std.testing.expectEqual(output.len, progress.output_written),
                }
                if (progress.input_read == 0 and progress.output_written == 0) return error.VortEncodeStalled;
            },
        }
    }
}

fn verifyBlocks(wire: []const u8, fixture: *const Fixture) !void {
    var blocks = try zstd.iterateNativeFrameBlocks(wire);
    try std.testing.expectEqual(@as(u64, window_size), blocks.header.window_size);
    try std.testing.expectEqual(fixture.checksum, blocks.header.has_checksum);
    try std.testing.expectEqual(if (fixture.pledge_size) @as(?u64, fixture.plain_len) else null, blocks.header.content_size);
    try std.testing.expectEqual(@as(u32, 0), blocks.header.dictionary_id);
    for (fixture.plans[0..fixture.block_count], 0..) |plan, index| {
        const block = (try blocks.next()) orelse return error.MissingProducedBlock;
        try std.testing.expectEqual(index + 1 == fixture.block_count, block.last);
        try std.testing.expectEqual(.compressed, block.block_type);
        const modes = try zstd.inspectNativeFrameBlockSequenceModesWithDictionary(wire, block, fixture.dictionary());
        try std.testing.expectEqual(@as(usize, 1), modes.sequence_count);
        try std.testing.expectEqual(plan[0].literal_len + plan[1].literal_len, modes.regenerated_literals_size);
    }
    try std.testing.expect((try blocks.next()) == null);
    try std.testing.expectEqual(wire.len, blocks.next_header_offset);
}

fn verifyDecoded(runtime: Runtime, wire: []const u8, fixture: *const Fixture) !void {
    var buffer: [max_plain_size]u8 = undefined;
    const decoded = buffer[0..fixture.plain_len];
    try runtime.decodeUsingDict(wire, decoded, fixture.preset[0..fixture.preset_len]);
    try std.testing.expectEqualSlices(u8, fixture.plain[0..fixture.plain_len], decoded);
}
