const std = @import("std");
const vort = @import("vort");
const br = vort.br;
const Runtime = @import("libbrotli_runtime.zig").Runtime;

const reference_version = (1 << 24) | (2 << 12);
const seeds = [_]u64{ 0x62a7950d, 0xc13fd477, 0x997e6905, 0x501d8293 };
// A full stored block grows the pending wire past its prefix allocation.
const block_len = 271;
const window_bits = 22;
const planned_quality = 5;
const first_boundary = 659;
const flush_boundary = 1063;
const plain_len = 1519;
const large_grant = 1024;
const no_failure = std.math.maxInt(usize);

const MetadataStart = *const fn (*anyopaque, usize) callconv(.c) void;
const MetadataChunk = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) void;
const SetMetadataCallbacks = *const fn (*anyopaque, MetadataStart, MetadataChunk, *anyopaque) callconv(.c) void;

const Operation = enum { process, metadata, flush, finish };
const ScheduleMode = enum { bulk, fragmented };

const Fixture = struct {
    plain: [plain_len]u8,
    initial_metadata: [19]u8,
    streamed_metadata: [37]u8,

    fn init(seed: u64) Fixture {
        var result: Fixture = undefined;
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        const pattern = "abcab sequence with repeated distances\n";
        for (&result.plain, 0..) |*byte, index| byte.* = pattern[index % pattern.len];
        random.bytes(result.plain[717..970]);
        random.bytes(&result.initial_metadata);
        random.bytes(&result.streamed_metadata);
        return result;
    }
};

const Schedule = struct {
    prng: std.Random.DefaultPrng,
    mode: ScheduleMode,

    fn inputGrant(self: *Schedule, remaining: usize) usize {
        if (self.mode == .bulk) return remaining;
        return @min(remaining, 1 + self.prng.random().uintLessThan(usize, 2 * block_len));
    }

    fn outputGrant(self: *Schedule) usize {
        if (self.mode == .bulk) return large_grant;
        const random = self.prng.random();
        return switch (random.uintLessThan(u8, 5)) {
            0 => 0,
            1 => 1,
            2 => large_grant,
            else => 2 + random.uintLessThan(usize, 13),
        };
    }
};

const Fault = struct {
    operation: Operation,
    progress: vort.Progress,
    reported: bool,
};

const Run = struct {
    wire: std.ArrayList(u8) = .empty,
    allocations: usize = 0,
    fault: ?Fault = null,
};

const Counts = struct {
    injected: usize = 0,
    reported: usize = 0,
    input_progress: usize = 0,
    output_progress: usize = 0,

    fn add(self: *Counts, fault: Fault) void {
        self.injected += 1;
        if (!fault.reported) return;
        self.reported += 1;
        self.input_progress += @intFromBool(fault.progress.input_read != 0);
        self.output_progress += @intFromBool(fault.progress.output_written != 0);
    }
};

pub fn verify(allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: Runtime) !void {
    if (runtime.encoder_version() != reference_version or runtime.decoder_version() != reference_version)
        return error.ReferenceVersionMismatch;
    var decoder = runtime.decoder;
    const set_metadata = decoder.lookup(SetMetadataCallbacks, "BrotliDecoderSetMetadataCallbacks") orelse
        return error.ReferenceUnavailable;
    try verifyEncoder(.stored, allocator, out, runtime, set_metadata);
    try verifyEncoder(.planned, allocator, out, runtime, set_metadata);
}

const EncoderKind = enum { stored, planned };

fn verifyEncoder(
    comptime kind: EncoderKind,
    allocator: std.mem.Allocator,
    out: *std.Io.Writer,
    runtime: Runtime,
    set_metadata: SetMetadataCallbacks,
) !void {
    var counts: Counts = .{};
    for (seeds) |seed| {
        verifySeed(kind, allocator, runtime, set_metadata, seed, &counts) catch |err| {
            std.debug.print("br_encoder_retry_schedule encoder={s} seed=0x{x} error={s}\n", .{
                @tagName(kind), seed, @errorName(err),
            });
            return err;
        };
    }
    if (counts.input_progress == 0 or counts.output_progress == 0) {
        std.debug.print("br_encoder_retry_schedule encoder={s} coverage={any}\n", .{ @tagName(kind), counts });
        return error.MissingFailureProgressCoverage;
    }
    try out.print(
        "br_encoder_retry_schedule=ok encoder={s} reference_version={x} seeds={d} block_len={d} " ++
            "injected={d} reported_oom={d} failure_input_progress={d} failure_output_progress={d}\n",
        .{ @tagName(kind), reference_version, seeds.len, block_len, counts.injected, counts.reported, counts.input_progress, counts.output_progress },
    );
}

fn verifySeed(
    comptime kind: EncoderKind,
    allocator: std.mem.Allocator,
    runtime: Runtime,
    set_metadata: SetMetadataCallbacks,
    seed: u64,
    counts: *Counts,
) !void {
    const fixture = Fixture.init(seed);
    var bulk = try encode(kind, allocator, &fixture, seed, .bulk, no_failure);
    defer bulk.wire.deinit(allocator);
    try decodeReference(runtime, set_metadata, bulk.wire.items, &fixture);
    var fragmented = try encode(kind, allocator, &fixture, seed, .fragmented, no_failure);
    defer fragmented.wire.deinit(allocator);
    try checkWire(bulk.wire.items, fragmented.wire.items);
    try decodeReference(runtime, set_metadata, fragmented.wire.items, &fixture);

    for (0..fragmented.allocations) |ordinal| {
        verifyRetry(kind, allocator, runtime, set_metadata, seed, &fixture, ordinal, fragmented.wire.items, counts) catch |err| {
            std.debug.print("br_encoder_retry_schedule allocation_ordinal={d}\n", .{ordinal});
            return err;
        };
    }
}

fn verifyRetry(
    comptime kind: EncoderKind,
    allocator: std.mem.Allocator,
    runtime: Runtime,
    set_metadata: SetMetadataCallbacks,
    seed: u64,
    fixture: *const Fixture,
    ordinal: usize,
    expected_wire: []const u8,
    counts: *Counts,
) !void {
    var retried = try encode(kind, allocator, fixture, seed, .fragmented, ordinal);
    defer retried.wire.deinit(allocator);
    const fault = retried.fault orelse return error.PhysicalFaultNotInjected;
    errdefer std.debug.print("br_encoder_retry_schedule operation={s} reported_oom={} input_read={d} output_written={d}\n", .{
        @tagName(fault.operation), fault.reported, fault.progress.input_read, fault.progress.output_written,
    });
    try checkWire(expected_wire, retried.wire.items);
    try decodeReference(runtime, set_metadata, retried.wire.items, fixture);
    counts.add(fault);
}

fn checkWire(expected: []const u8, actual: []const u8) !void {
    if (std.mem.findDiff(u8, expected, actual)) |offset| {
        std.debug.print("br_encoder_retry_schedule wire_offset={d} expected_size={d} actual_size={d}\n", .{ offset, expected.len, actual.len });
        return error.VortWireMismatch;
    }
}

fn encode(
    comptime kind: EncoderKind,
    allocator: std.mem.Allocator,
    fixture: *const Fixture,
    seed: u64,
    mode: ScheduleMode,
    fail_index: usize,
) !Run {
    // Force capacity growth through allocation so the measured ordinals are
    // independent of whether the caller's allocator can grow buffers in place.
    var heap = std.testing.FailingAllocator.init(allocator, .{ .fail_index = fail_index, .resize_fail_index = 0 });
    var schedule: Schedule = .{ .prng = .init(seed), .mode = mode };
    var run: Run = .{};
    errdefer run.wire.deinit(allocator);
    {
        const Encoder = if (kind == .stored) br.IncrementalStoredStreamEncoder else br.IncrementalPlannedStreamEncoder;
        var options: Encoder.Options = .{ .block_len = block_len };
        options.stream.window_bits = window_bits;
        options.stream.metadata = &fixture.initial_metadata;
        if (kind == .planned) options.stream.quality = planned_quality;
        var encoder = Encoder.initWithOptions(heap.allocator(), options);
        defer encoder.deinit();

        try pump(&encoder, allocator, &heap, &schedule, &run, .process, fixture.plain[0..first_boundary]);
        try encoder.beginMetadata(fixture.streamed_metadata.len);
        try pump(&encoder, allocator, &heap, &schedule, &run, .metadata, &fixture.streamed_metadata);
        try pump(&encoder, allocator, &heap, &schedule, &run, .process, fixture.plain[first_boundary..flush_boundary]);
        encoder.flush();
        try pump(&encoder, allocator, &heap, &schedule, &run, .flush, "");
        try pump(&encoder, allocator, &heap, &schedule, &run, .process, fixture.plain[flush_boundary..]);
        try encoder.finish();
        try pump(&encoder, allocator, &heap, &schedule, &run, .finish, "");
        const finished = encoder.snapshot();
        if (!finished.done or finished.stream_count != 1 or finished.input_read != fixture.plain.len or
            finished.output_written != run.wire.items.len or finished.metadata_pending or finished.pending_output != 0)
            return error.VortFinishMismatch;
    }
    if (heap.allocated_bytes != heap.freed_bytes) return error.VortEncoderAllocationLeak;
    run.allocations = heap.alloc_index;
    return run;
}

fn pump(
    encoder: anytype,
    allocator: std.mem.Allocator,
    heap: *std.testing.FailingAllocator,
    schedule: *Schedule,
    run: *Run,
    operation: Operation,
    input: []const u8,
) !void {
    var consumed: usize = 0;
    var offer_end: usize = 0;
    var retry = false;
    for (0..8192) |_| {
        // After an error, retry exactly the remaining portion of that offer,
        // including an empty offer when the failed call committed it all.
        if (!retry and consumed == offer_end)
            offer_end += schedule.inputGrant(input.len - consumed);
        retry = false;
        const offered = input[consumed..offer_end];
        var scratch: [large_grant]u8 = undefined;
        const output = scratch[0..schedule.outputGrant()];
        const before = encoder.snapshot();
        const outcome = if (operation == .metadata)
            encoder.stepMetadataDetailed(offered, output)
        else
            encoder.stepDetailed(offered, output);
        const progress = switch (outcome) {
            .result => |result| result.progress,
            .failure => |failure| failure.progress,
        };
        if (progress.input_read > offered.len or progress.output_written > output.len)
            return error.VortProgressOutOfBounds;
        const after = encoder.snapshot();
        if (after.output_written != before.output_written + progress.output_written)
            return error.VortOutputProgressMismatch;
        if (operation == .metadata) {
            if (after.input_read != before.input_read or progress.input_read > before.metadata_bytes or
                after.metadata_bytes != before.metadata_bytes - progress.input_read)
                return error.VortMetadataProgressMismatch;
        } else if (after.input_read != before.input_read + progress.input_read) {
            return error.VortInputProgressMismatch;
        }
        consumed += progress.input_read;
        try run.wire.appendSlice(allocator, output[0..progress.output_written]);

        if (heap.has_induced_failure and run.fault == null) {
            run.fault = .{ .operation = operation, .progress = progress, .reported = outcome == .failure };
            heap.fail_index = no_failure;
            if (outcome == .failure) {
                if (outcome.failure.err != error.OutOfMemory) return outcome.failure.err;
                retry = true;
                continue;
            }
        }
        switch ((try outcome.unwrap()).status) {
            .need_input => {
                if (consumed != offer_end or operation == .finish) return error.VortUnexpectedStatus;
                if (consumed == input.len and !after.metadata_pending and !after.flush_requested) return;
            },
            .need_output => if (progress.input_read == 0 and progress.output_written == 0 and output.len != 0)
                return error.VortEncoderStalled,
            .done => {
                if (operation != .finish or consumed != input.len) return error.VortUnexpectedStatus;
                return;
            },
        }
    }
    return error.VortEncoderStalled;
}

const MetadataObserver = struct {
    expected: [2][]const u8,
    next: usize = 0,
    remaining: []const u8 = "",
    valid: bool = true,

    fn start(context: *anyopaque, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        if (!self.valid) return;
        if (self.remaining.len != 0) {
            self.valid = false;
            return;
        }
        // Planned flush can emit an empty metadata block to seal its bit tail.
        if (size == 0) return;
        if (self.next == self.expected.len or size != self.expected[self.next].len) {
            self.valid = false;
            return;
        }
        self.remaining = self.expected[self.next];
        self.next += 1;
    }

    fn chunk(context: *anyopaque, data: [*]const u8, size: usize) callconv(.c) void {
        const self: *MetadataObserver = @ptrCast(@alignCast(context));
        if (!self.valid) return;
        if (size > self.remaining.len or !std.mem.eql(u8, data[0..size], self.remaining[0..size])) {
            self.valid = false;
            return;
        }
        self.remaining = self.remaining[size..];
    }
};

fn decodeReference(runtime: Runtime, set_metadata: SetMetadataCallbacks, wire: []const u8, fixture: *const Fixture) !void {
    const state = runtime.create_decoder(null, null, null) orelse return error.ReferenceDecodeFailed;
    defer runtime.destroy_decoder(state);
    var metadata: MetadataObserver = .{ .expected = .{ &fixture.initial_metadata, &fixture.streamed_metadata } };
    set_metadata(@ptrCast(state), MetadataObserver.start, MetadataObserver.chunk, &metadata);

    var decoded: [plain_len + 1]u8 = undefined;
    var available_out: usize = decoded.len;
    var next_out: [*]u8 = &decoded;
    if (wire.len == 0) return error.ReferenceDecodeFailed;
    for (0..wire.len) |offset| {
        var available_in: usize = 1;
        var next_in: [*]const u8 = wire[offset..].ptr;
        const status = runtime.decompress_stream(state, &available_in, &next_in, &available_out, &next_out, null);
        const expected_status: c_int = if (offset + 1 == wire.len) 1 else 2;
        if (status != expected_status or available_in != 0) return error.ReferenceDecodeFailed;
    }
    if (decoded.len - available_out != fixture.plain.len or !std.mem.eql(u8, &fixture.plain, decoded[0..plain_len]))
        return error.ReferencePlaintextMismatch;
    if (!metadata.valid or metadata.next != metadata.expected.len or metadata.remaining.len != 0)
        return error.ReferenceMetadataMismatch;
}
