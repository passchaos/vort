//! Check raw stored DEFLATE output across backpressure and allocation retries.
const std = @import("std");
const Encoder = @import("codec").RawDeflateIncrementalStoredEncoder;
const reference = @import("incremental_relaxed/reference.zig");
const C = reference.C;
const Status = @FieldType(Encoder.StepOutcome, "result").Status;

const fixture_count = 12;
const max_block_len = 193;
const max_plain_len = 5 * max_block_len + 13;
const bulk_output_len = max_plain_len + 96;

const Phase = enum { feed, partial, sync, block, full, finish };
const Segment = struct { end: usize, boundary: Phase };

const Fixture = struct {
    plain: [max_plain_len]u8 = undefined,
    block_len: usize,
    segments: [5]Segment = undefined,
    segment_count: usize = 5,
    primed: bool,

    fn init(seed: u64, row: usize) Fixture {
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        const block_len: usize = random.intRangeAtMost(u8, 65, max_block_len);
        // Leave input beyond the first block so its reservation can fail in
        // the same step that drained the primed byte and buffered plaintext.
        const first_end = if (row < fixture_count - 2) 1 else block_len + 1;
        var fixture: Fixture = .{ .block_len = block_len, .primed = row % 2 == 1 };
        fixture.segments = .{
            .{ .end = first_end, .boundary = .partial },
            .{ .end = first_end, .boundary = .sync },
            .{ .end = 2 * block_len + 7, .boundary = .block },
            .{ .end = 4 * block_len - 11, .boundary = .full },
            .{ .end = 5 * block_len + 13, .boundary = .finish },
        };
        if (row < 2) {
            // A cold writer can fail while publishing its first, final block.
            fixture.segment_count = 1;
            fixture.segments[0] = .{ .end = 0, .boundary = .finish };
        }
        random.bytes(fixture.plain[0..fixture.plainLen()]);
        return fixture;
    }

    fn plainLen(self: *const Fixture) usize {
        return self.segments[self.segment_count - 1].end;
    }
};

// Move every growing allocation to make the fault ordinals independent of
// the backing allocator's ability to grow in place. Reject one actual request.
const Moving = struct {
    backing: std.mem.Allocator,
    fail_at: ?usize = null,
    attempts: usize = 0,
    failures: usize = 0,
    live_bytes: usize = 0,

    fn allocator(self: *Moving) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = alloc,
            .resize = std.mem.Allocator.noResize,
            .remap = std.mem.Allocator.noRemap,
            .free = free,
        } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Moving = @ptrCast(@alignCast(context));
        const attempt = self.attempts;
        self.attempts += 1;
        if (self.fail_at == attempt) {
            self.failures += 1;
            return null;
        }
        const bytes = self.backing.rawAlloc(len, alignment, ra) orelse return null;
        self.live_bytes += len;
        return bytes;
    }

    fn free(context: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Moving = @ptrCast(@alignCast(context));
        self.live_bytes -= bytes.len;
        self.backing.rawFree(bytes, alignment, ra);
    }
};

const Evidence = struct {
    failures: usize = 0,
    input_oom: usize = 0,
    output_oom: usize = 0,
    both_oom: usize = 0,
    buffered_oom: usize = 0,
    bit_tail_oom: usize = 0,
    partial_oom: usize = 0,
    finish_oom: usize = 0,
    zero_output_backpressure: usize = 0,

    fn add(self: *Evidence, other: Evidence) void {
        inline for (comptime std.meta.fieldNames(Evidence)) |name|
            @field(self, name) += @field(other, name);
    }
};

const Run = struct {
    wire: []u8,
    allocation_attempts: usize,
    evidence: Evidence,
};

const Driver = struct {
    encoder: *Encoder,
    heap: *Moving,
    allocator: std.mem.Allocator,
    random: std.Random,
    bulk: bool,
    consumed: usize = 0,
    wire: std.ArrayList(u8) = .empty,
    evidence: Evidence = .{},
    steps: usize = 0,

    fn feed(self: *Driver, plain: []const u8, end: usize) !void {
        while (self.consumed < end) {
            const offered_end = if (self.bulk) end else @min(end, self.consumed + self.random.intRangeAtMost(u8, 1, 251));
            while (self.consumed < offered_end) {
                const status = (try self.step(plain[self.consumed..offered_end], .feed)) orelse continue;
                if (status == .done or (status == .need_input and self.consumed != offered_end))
                    return error.StoredRetryFeedStatus;
            }
        }
    }

    fn boundary(self: *Driver, phase: Phase) !void {
        switch (phase) {
            .feed => unreachable,
            .partial => self.encoder.partialFlush(),
            .sync => self.encoder.flush(),
            .block => self.encoder.blockFlush(),
            .full => self.encoder.fullFlush(),
            .finish => self.encoder.finish(),
        }
        const expected: Status = if (phase == .finish) .done else .need_input;
        while (true) {
            const status = (try self.step("", phase)) orelse continue;
            if (status == expected) break;
            if (status != .need_output) return error.StoredRetryBoundaryStatus;
        }
        const snapshot = self.encoder.snapshot();
        if (snapshot.buffered_input != 0 or snapshot.pending_output != 0 or snapshot.flushing or
            snapshot.done != (phase == .finish) or snapshot.pending_bits != @as(u3, if (phase == .partial) 2 else 0))
            return error.StoredRetryBoundaryState;
    }

    fn step(self: *Driver, input: []const u8, phase: Phase) !?Status {
        self.steps += 1;
        if (self.steps > 8 * bulk_output_len) return error.StoredRetryStalled;
        var buffer: [bulk_output_len]u8 = undefined;
        const output_len: usize = if (self.bulk) buffer.len else switch (self.random.uintLessThan(u8, 8)) {
            0 => 0,
            1 => 1,
            2 => buffer.len,
            else => self.random.intRangeAtMost(u8, 2, 31),
        };
        const output = buffer[0..output_len];
        const sentinel: u8 = 0xab;
        @memset(output, sentinel);
        const previous_failures = self.heap.failures;
        const outcome: Encoder.StepOutcome = if (self.bulk)
            .{ .result = try self.encoder.step(input, output) }
        else
            self.encoder.stepDetailed(input, output);
        const progress = switch (outcome) {
            .result => |value| value.progress,
            .failure => |value| value.progress,
        };
        if (progress.input_read > input.len or progress.output_written > output.len or
            !std.mem.allEqual(u8, output[progress.output_written..], sentinel))
            return error.StoredRetryInvalidProgress;
        self.consumed += progress.input_read;
        try self.wire.appendSlice(self.allocator, output[0..progress.output_written]);

        const snapshot = self.encoder.snapshot();
        if (snapshot.input_read != self.consumed or snapshot.output_written != self.wire.items.len)
            return error.StoredRetrySnapshotProgress;
        errdefer std.debug.print("stored retry phase={s} input={d} output={d} buffered={d} pending={d} pending_bits={d} attempts={d}\n", .{
            @tagName(phase), self.consumed, self.wire.items.len, snapshot.buffered_input, snapshot.pending_output, snapshot.pending_bits, self.heap.attempts,
        });
        switch (outcome) {
            .result => |value| {
                if (self.heap.failures != previous_failures) return error.StoredRetryMaskedFault;
                if (value.status == .need_output) {
                    if (progress.output_written != output.len) return error.StoredRetryBackpressure;
                    self.evidence.zero_output_backpressure += @intFromBool(output.len == 0);
                }
                return value.status;
            },
            .failure => |value| {
                if (value.err != error.OutOfMemory or self.heap.failures != previous_failures + 1) return value.err;
                if (snapshot.done or snapshot.pending_output != 0 or snapshot.finishing != (phase == .finish) or
                    snapshot.flushing != (phase != .feed and phase != .finish))
                    return error.StoredRetryFailureState;
                self.evidence.failures += 1;
                self.evidence.input_oom += @intFromBool(progress.input_read != 0);
                self.evidence.output_oom += @intFromBool(progress.output_written != 0);
                self.evidence.both_oom += @intFromBool(progress.input_read != 0 and progress.output_written != 0);
                self.evidence.buffered_oom += @intFromBool(snapshot.buffered_input != 0);
                self.evidence.bit_tail_oom += @intFromBool(snapshot.pending_bits != 0);
                self.evidence.partial_oom += @intFromBool(phase == .partial);
                self.evidence.finish_oom += @intFromBool(phase == .finish);
                return null;
            },
        }
    }
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer) !void {
    var totals: Evidence = .{};
    for (0..fixture_count) |row| {
        const seed = 0xf95f_39bd_3bba_abec +% (0x9e37_79b9_7f4a_7c15 *% @as(u64, @intCast(row)));
        const fixture = Fixture.init(seed, row);
        const plain = fixture.plain[0..fixture.plainLen()];
        errdefer std.debug.print("stored retry row={d} seed=0x{x} block_len={d} plain_len={d} primed={}\n", .{
            row, seed, fixture.block_len, plain.len, fixture.primed,
        });

        const bulk = try encode(allocator, &fixture, seed, true, null);
        defer allocator.free(bulk.wire);
        try verifyUpstream(bulk.wire, plain);
        const fragmented = try encode(allocator, &fixture, seed, false, null);
        defer allocator.free(fragmented.wire);
        try verifyWire(bulk.wire, fragmented.wire, plain);
        totals.add(fragmented.evidence);
        if (fragmented.allocation_attempts == 0) return error.StoredRetryNoAllocations;

        for (0..fragmented.allocation_attempts) |attempt| {
            errdefer std.debug.print("stored retry rejected allocation={d}\n", .{attempt});
            const retried = try encode(allocator, &fixture, seed, false, attempt);
            defer allocator.free(retried.wire);
            try verifyWire(bulk.wire, retried.wire, plain);
            totals.add(retried.evidence);
        }
    }
    if (totals.both_oom == 0 or totals.buffered_oom == 0 or totals.bit_tail_oom == 0 or
        totals.partial_oom == 0 or totals.finish_oom == 0 or totals.zero_output_backpressure == 0)
    {
        std.debug.print("stored retry coverage missing: {any}\n", .{totals});
        return error.StoredRetryMissingCoverage;
    }
    try out.print("deflate_stored_retry_schedule_ok zlib={s} fixtures={d} exact_wire_checks={d} allocation_failures={d} input_oom={d} output_oom={d} both_oom={d} buffered_oom={d} bit_tail_oom={d} partial_oom={d} finish_oom={d} zero_output_backpressure={d}\n", .{
        std.mem.span(C.zlibVersion()), fixture_count,       fixture_count + totals.failures, totals.failures,    totals.input_oom,  totals.output_oom,
        totals.both_oom,               totals.buffered_oom, totals.bit_tail_oom,             totals.partial_oom, totals.finish_oom, totals.zero_output_backpressure,
    });
}

fn encode(allocator: std.mem.Allocator, fixture: *const Fixture, seed: u64, bulk: bool, fail_at: ?usize) !Run {
    var prng = std.Random.DefaultPrng.init(seed ^ 0x0f74_6477_88e1_2f4b);
    var heap: Moving = .{ .backing = allocator };
    var driver: Driver = .{ .encoder = undefined, .heap = &heap, .allocator = allocator, .random = prng.random(), .bulk = bulk };
    errdefer driver.wire.deinit(allocator);
    {
        var encoder = Encoder.initExactSize(heap.allocator(), .{ .block_len = fixture.block_len }, @intCast(fixture.plainLen()));
        defer encoder.deinit();
        driver.encoder = &encoder;
        if (fixture.primed) {
            // Non-final fixed header (010), then the seven zero EOB bits.
            try encoder.primeBits(10, 0b010);
            const primed = encoder.snapshot();
            if (primed.pending_output != 1 or primed.pending_bits != 2) return error.StoredRetryPrimeState;
        }
        heap.attempts = 0;
        heap.fail_at = fail_at;
        for (fixture.segments[0..fixture.segment_count]) |segment| {
            try driver.feed(fixture.plain[0..fixture.plainLen()], segment.end);
            try driver.boundary(segment.boundary);
        }
        if (driver.consumed != fixture.plainLen()) return error.StoredRetryIncompleteInput;
    }
    if (heap.live_bytes != 0 or heap.failures != @intFromBool(fail_at != null) or driver.evidence.failures != heap.failures)
        return error.StoredRetryAllocationAccounting;
    return .{ .wire = try driver.wire.toOwnedSlice(allocator), .allocation_attempts = heap.attempts, .evidence = driver.evidence };
}

fn verifyWire(baseline: []const u8, wire: []const u8, plain: []const u8) !void {
    if (!std.mem.eql(u8, baseline, wire)) return error.StoredRetryWireMismatch;
    try verifyUpstream(wire, plain);
}

fn verifyUpstream(wire: []const u8, plain: []const u8) !void {
    var stream: C.z_stream = std.mem.zeroes(C.z_stream);
    if (C.inflateInit2_(&stream, reference.bits(.raw), C.ZLIB_VERSION, @sizeOf(C.z_stream)) != C.Z_OK)
        return error.StoredRetryLibzInit;
    defer _ = C.inflateEnd(&stream);
    stream.next_in = @constCast(wire.ptr);
    stream.avail_in = @intCast(wire.len);
    var produced: usize = 0;
    while (true) {
        const before = stream.avail_in;
        var output: [37]u8 = undefined;
        stream.next_out = &output;
        stream.avail_out = output.len;
        const status = C.inflate(&stream, C.Z_NO_FLUSH);
        const written = output.len - stream.avail_out;
        if (written > plain.len - produced or !std.mem.eql(u8, output[0..written], plain[produced..][0..written]))
            return error.StoredRetryLibzPlaintext;
        produced += written;
        if (status == C.Z_STREAM_END) {
            if (stream.avail_in != 0 or stream.total_in != wire.len or stream.total_out != produced or produced != plain.len)
                return error.StoredRetryLibzProgress;
            return;
        }
        if (status != C.Z_OK or (before == stream.avail_in and written == 0)) return error.StoredRetryLibzInflate;
    }
}
