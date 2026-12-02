//! Public incremental recovery: preserve delivered bytes and retry only suffixes.
const std = @import("std");
const core = @import("../../../core.zig");
const checksum = @import("../../../checksum.zig");
const a = std.testing.allocator;
const Format = enum { raw, zlib, gzip };
const Kind = enum { fixed, best };
const Phase = enum { feed, block_flush, partial_flush, sync_flush, full_flush, finish };
const output_limit = 4096;
const wire_capacity = 8192;
const guard_len = 16;

const Evidence = struct {
    phase: Phase = .feed,
    ordinal: usize = 0,
    allocation_bytes: usize = 0,
    byte_aligned: bool = false,
    matcher_position: core.StreamCount = 0,
    raw_input: core.StreamCount = 0,
    raw_output: core.StreamCount = 0,
    raw_pending_bits: u3 = 0,
    token_capacity: usize = 0,
    outer_input: core.StreamCount = 0,
    outer_output: core.StreamCount = 0,
};

const Growth = struct {
    old_bytes: usize,
    new_bytes: usize,
    live_before: usize,
    live_during: usize,
};

/// Reject exactly one actual allocation request. Resize/remap never succeeds,
/// so real ArrayList growth moves storage while the old allocation is live.
const Moving = struct {
    fail_at: ?usize = null,
    calls: usize = 0,
    failed: usize = 0,
    live: usize = 0,
    moves: usize = 0,
    growth_from: ?struct { pointer: [*]u8, bytes: usize } = null,
    growth: ?Growth = null,
    phase: Phase = .feed,
    observer: ?*const fn (*anyopaque) Evidence = null,
    observer_context: ?*anyopaque = null,
    evidence: Evidence = .{},

    fn allocator(self: *Moving) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }
    const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Moving = @ptrCast(@alignCast(ctx));
        const ordinal = self.calls;
        self.calls += 1;
        const previous = self.growth_from;
        self.growth_from = null;
        if (self.failed == 0 and self.fail_at == ordinal) {
            self.failed = 1;
            if (self.observer) |observe| self.evidence = observe(self.observer_context.?);
            self.evidence.phase = self.phase;
            self.evidence.ordinal = ordinal;
            self.evidence.allocation_bytes = len;
            self.evidence.byte_aligned = alignment == std.mem.Alignment.of(u8);
            return null;
        }
        const memory = a.rawAlloc(len, alignment, ra) orelse return null;
        const before = self.live;
        self.live += len;
        if (previous) |old| {
            std.debug.assert(memory != old.pointer and len > old.bytes);
            self.moves += 1;
            if (self.growth == null) self.growth = .{ .old_bytes = old.bytes, .new_bytes = len, .live_before = before, .live_during = self.live };
        }
        return memory;
    }
    fn resize(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, len: usize, _: usize) bool {
        const self: *Moving = @ptrCast(@alignCast(ctx));
        if (memory.len != 0 and len > memory.len) self.growth_from = .{ .pointer = memory.ptr, .bytes = memory.len };
        return false;
    }
    fn remap(ctx: *anyopaque, memory: []u8, _: std.mem.Alignment, len: usize, _: usize) ?[*]u8 {
        const self: *Moving = @ptrCast(@alignCast(ctx));
        if (memory.len != 0 and len > memory.len) self.growth_from = .{ .pointer = memory.ptr, .bytes = memory.len };
        return null;
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Moving = @ptrCast(@alignCast(ctx));
        @memset(memory, 0xde);
        self.live -= memory.len;
        a.rawFree(memory, alignment, ra);
    }
};

fn rawOf(comptime E: type, encoder: *E) if (@hasField(E, "raw")) @TypeOf(&encoder.raw) else *E {
    return if (@hasField(E, "raw")) &encoder.raw else encoder;
}

fn Observe(comptime E: type) type {
    return struct {
        fn read(ctx: *anyopaque) Evidence {
            const encoder: *E = @ptrCast(@alignCast(ctx));
            const outer = encoder.snapshot();
            const raw = rawOf(E, encoder);
            const state = raw.snapshot();
            return .{
                .matcher_position = raw.matchFinderSnapshot().absolute_position,
                .raw_input = state.input_read,
                .raw_output = state.output_written,
                .raw_pending_bits = state.pending_bits,
                .token_capacity = state.retained_token_capacity,
                .outer_input = outer.input_read,
                .outer_output = outer.output_written,
            };
        }
    };
}

const Metrics = struct {
    failures: usize = 0,
    committed_input_errors: usize = 0,
    committed_output_errors: usize = 0,
    wrapper_body_progress_errors: usize = 0,
    fixed_post_plan_wire_errors: usize = 0,
    partial_bit_boundaries: usize = 0,
    retry_wire_differences: usize = 0,
    moving_growths: usize = 0,

    fn add(self: *Metrics, other: Metrics) void {
        inline for (comptime std.meta.fieldNames(Metrics)) |field| @field(self, field) += @field(other, field);
    }
};

const Run = struct { wire: []u8, allocation_calls: usize, moves: usize, metrics: Metrics, evidence: Evidence, growth: ?Growth };
const Script = struct { ends: []const usize, boundaries: []const Phase };

fn Driver(comptime E: type, comptime format: Format) type {
    return struct {
        encoder: *E,
        heap: *Moving,
        wire: *std.ArrayList(u8),
        quantum: usize,
        convenience: bool,
        consumed: usize = 0,
        steps: usize = 0,
        metrics: Metrics = .{},
        const Self = @This();
        const Step = struct { status: core.StepResult.Status, failed: bool };

        fn step(self: *Self, offered: []const u8, phase: Phase) !Step {
            self.steps += 1;
            try std.testing.expect(self.steps < 2048);
            var scratch: [output_limit + 2 * guard_len]u8 = @splat(0xa5);
            const output = scratch[guard_len..][0..self.quantum];
            const before = self.encoder.snapshot();
            const raw_before = rawOf(E, self.encoder).snapshot();
            try std.testing.expectEqual(core.stream_count.fromLocal(self.consumed), before.input_read);
            try std.testing.expectEqual(core.stream_count.fromLocal(self.wire.items.len), before.output_written);
            var prefix: [wire_capacity]u8 = undefined;
            const prefix_len = self.wire.items.len;
            @memcpy(prefix[0..prefix_len], self.wire.items);
            self.heap.phase = phase;
            var progress: core.Progress = undefined;
            var result: Step = .{ .status = .need_output, .failed = false };
            if (self.convenience) {
                const normal = try self.encoder.step(offered, output);
                progress = normal.progress;
                result.status = normal.status;
            } else switch (self.encoder.stepDetailed(offered, output)) {
                .result => |normal| {
                    progress = normal.progress;
                    result.status = normal.status;
                },
                .failure => |failure| {
                    if (failure.err != error.OutOfMemory) return failure.err;
                    progress = failure.progress;
                    result.failed = true;
                    self.metrics.failures += 1;
                    self.metrics.committed_input_errors += @intFromBool(progress.input_read != 0);
                    self.metrics.committed_output_errors += @intFromBool(progress.output_written != 0);
                },
            }
            const after = self.encoder.snapshot();
            const raw_after = rawOf(E, self.encoder).snapshot();
            try std.testing.expect(progress.input_read <= offered.len);
            try std.testing.expect(progress.output_written <= output.len);
            try std.testing.expect(after.input_read >= before.input_read and after.output_written >= before.output_written);
            try std.testing.expectEqual(core.stream_count.fromLocal(progress.input_read), after.input_read - before.input_read);
            try std.testing.expectEqual(core.stream_count.fromLocal(progress.output_written), after.output_written - before.output_written);
            try std.testing.expectEqualSlices(u8, prefix[0..prefix_len], self.wire.items);
            for (scratch[0..guard_len]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
            for (scratch[guard_len + self.quantum ..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
            for (output[progress.output_written..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
            self.consumed += progress.input_read;
            try std.testing.expect(self.wire.items.len + progress.output_written <= wire_capacity);
            self.wire.appendSliceAssumeCapacity(output[0..progress.output_written]);
            try std.testing.expectEqual(core.stream_count.fromLocal(self.consumed), after.input_read);
            try std.testing.expectEqual(core.stream_count.fromLocal(self.wire.items.len), after.output_written);
            if (comptime format != .raw) {
                try std.testing.expectEqual(raw_after.input_read, after.input_read);
                const header: usize = if (format == .zlib) 2 else 10;
                const footer: usize = if (format == .zlib) 4 else 8;
                const after_header = self.wire.items.len -| header;
                // Every raw byte is either delivered past the header or
                // retained in the wrapper's own pending list. A lost
                // scratch-to-pending transfer would break this conservation
                // before the checksum/decode oracle is reached.
                const wrapper_retained = after.pending_output - raw_after.pending_output;
                const header_retained = header -| self.wire.items.len;
                const accounted = after_header + (wrapper_retained -| header_retained);
                try std.testing.expect(core.stream_count.fromLocal(accounted) >= raw_after.output_written);
                const trailer_bytes = core.stream_count.fromLocal(accounted) - raw_after.output_written;
                try std.testing.expect(trailer_bytes <= footer);
                if (!raw_after.done) try std.testing.expectEqual(@as(core.StreamCount, 0), trailer_bytes);
                if (after.done) try std.testing.expectEqual(core.stream_count.fromLocal(footer), trailer_bytes);
                if (result.failed and raw_after.output_written > raw_before.output_written)
                    self.metrics.wrapper_body_progress_errors += 1;
            }
            return result;
        }

        fn feed(self: *Self, input: []const u8, end: usize) !void {
            var retry = false;
            while (self.consumed < end or retry) {
                const before = self.consumed;
                const delivered = self.wire.items.len;
                const result = try self.step(input[self.consumed..end], .feed);
                retry = result.failed;
                if (result.failed) continue;
                try std.testing.expect(result.status != .done);
                if (self.consumed != end)
                    try std.testing.expect(self.consumed != before or self.wire.items.len != delivered);
            }
        }

        fn boundary(self: *Self, phase: Phase) !void {
            switch (phase) {
                .block_flush => self.encoder.blockFlush(),
                .partial_flush => self.encoder.partialFlush(),
                .sync_flush => self.encoder.flush(),
                .full_flush => self.encoder.fullFlush(),
                else => unreachable,
            }
            while (true) {
                const result = try self.step("", phase);
                if (result.failed) continue;
                if (result.status == .need_input) break;
                try std.testing.expect(result.status == .need_output);
            }
            try std.testing.expect(!self.encoder.snapshot().flushing);
            if (phase == .partial_flush and self.encoder.snapshot().pending_bits != 0)
                self.metrics.partial_bit_boundaries += 1;
        }

        fn finish(self: *Self) !void {
            self.encoder.finish();
            while (true) {
                const result = try self.step("", .finish);
                if (result.failed) continue;
                if (result.status == .done) break;
                try std.testing.expect(result.status == .need_output);
            }
            const before = self.encoder.snapshot();
            const done = self.encoder.stepDetailed("", &.{});
            switch (done) {
                .result => |value| {
                    try std.testing.expectEqual(core.StepResult.Status.done, value.status);
                    try std.testing.expectEqualDeep(core.Progress{}, value.progress);
                },
                .failure => return error.TestUnexpectedResult,
            }
            try std.testing.expectEqualDeep(before, self.encoder.snapshot());
        }
    };
}

fn options(comptime E: type, input_len: usize) E.Options {
    var result: E.Options = .{};
    if (@hasField(E.Options, "raw")) {
        result.raw.block_len = 32;
        result.raw.max_input_len = core.stream_count.fromLocal(input_len);
        result.raw.compression.parser = .hash;
    } else {
        result.block_len = 32;
        result.max_input_len = core.stream_count.fromLocal(input_len);
        result.compression.parser = .hash;
    }
    return result;
}

fn execute(comptime E: type, comptime format: Format, comptime kind: Kind, input: []const u8, script: Script, quantum: usize, fail_at: ?usize, convenience: bool) !Run {
    return executeWithBlock(E, format, kind, input, script, quantum, fail_at, convenience, 32);
}

fn executeWithBlock(comptime E: type, comptime format: Format, comptime kind: Kind, input: []const u8, script: Script, quantum: usize, fail_at: ?usize, convenience: bool, block_len: usize) !Run {
    var heap: Moving = .{ .fail_at = fail_at };
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(a);
    try wire.ensureTotalCapacityPrecise(a, wire_capacity);
    const original = try a.dupe(u8, input);
    defer a.free(original);
    var metrics: Metrics = .{};
    {
        var configured = options(E, input.len);
        if (@hasField(E.Options, "raw")) configured.raw.block_len = block_len else configured.block_len = block_len;
        var encoder = E.initExactSize(heap.allocator(), configured, core.stream_count.fromLocal(input.len));
        defer encoder.deinit();
        heap.observer = &Observe(E).read;
        heap.observer_context = &encoder;
        var driver: Driver(E, format) = .{ .encoder = &encoder, .heap = &heap, .wire = &wire, .quantum = quantum, .convenience = convenience };
        try std.testing.expectEqual(script.ends.len - 1, script.boundaries.len);
        for (script.ends, 0..) |end, index| {
            try driver.feed(input, end);
            if (index < script.boundaries.len) try driver.boundary(script.boundaries[index]);
        }
        try driver.finish();
        try std.testing.expectEqual(input.len, driver.consumed);
        try std.testing.expectEqualSlices(u8, original, input);
        metrics = driver.metrics;
    }
    try std.testing.expectEqual(@as(usize, 0), heap.live);
    if (fail_at != null) {
        try std.testing.expectEqual(@as(usize, 1), heap.failed);
        try std.testing.expectEqual(@as(usize, 1), metrics.failures);
        const observed = heap.evidence;
        // Fixed/hash planning updates matcher_position only after the complete
        // token plan. That codec's subsequent byte-aligned requests reserve
        // or publish wire bytes; pending bits may still be zero at reservation.
        // Observe these public values at rejection, not from an ordinal.
        if (kind == .fixed and observed.byte_aligned and observed.token_capacity != 0 and
            observed.matcher_position > observed.raw_input)
            metrics.fixed_post_plan_wire_errors += 1;
    } else try std.testing.expectEqual(@as(usize, 0), metrics.failures);
    return .{ .wire = try wire.toOwnedSlice(a), .allocation_calls = heap.calls, .moves = heap.moves, .metrics = metrics, .evidence = heap.evidence, .growth = heap.growth };
}

fn verify(comptime C: type, comptime format: Format, wire: []const u8, input: []const u8) !void {
    const decoded = switch (format) {
        .raw => try C.decodeRawAutoAlloc(a, wire),
        .zlib => try C.decodeZlibAlloc(a, wire),
        .gzip => try C.decodeGzipAlloc(a, wire),
    };
    defer a.free(decoded);
    try std.testing.expectEqualSlices(u8, input, decoded);
    if (format == .zlib) {
        try std.testing.expect(wire.len >= 4);
        try std.testing.expectEqual(checksum.adler32(input), std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .big));
    } else if (format == .gzip) {
        try std.testing.expect(wire.len >= 8);
        try std.testing.expectEqual(checksum.crc32(input), std.mem.readInt(u32, wire[wire.len - 8 ..][0..4], .little));
        try std.testing.expectEqual(@as(u32, @intCast(input.len)), std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .little));
    }
}

fn sweep(comptime C: type, comptime E: type, comptime format: Format, comptime kind: Kind) !Metrics {
    var input: [193]u8 = undefined;
    @memset(input[0..32], 'A');
    var random: u32 = 0x7251a93f;
    for (input[32..]) |*byte| {
        random ^= random << 13;
        random ^= random >> 17;
        random ^= random << 5;
        byte.* = @truncate(random);
    }
    const script: Script = .{ .ends = &.{ 65, 102, 145, 177, 193 }, .boundaries = &.{ .block_flush, .partial_flush, .sync_flush, .full_flush } };
    var totals: Metrics = .{};
    const reference = try execute(E, format, kind, &input, script, 4096, null, true);
    defer a.free(reference.wire);
    try verify(C, format, reference.wire, &input);
    for ([_]usize{ 1, 3, 4096 }) |quantum| {
        const baseline = try execute(E, format, kind, &input, script, quantum, null, false);
        defer a.free(baseline.wire);
        try std.testing.expectEqualSlices(u8, reference.wire, baseline.wire);
        try std.testing.expect(baseline.allocation_calls != 0);
        totals.moving_growths += baseline.moves;
        for (0..baseline.allocation_calls) |ordinal| {
            const recovered = try execute(E, format, kind, &input, script, quantum, ordinal, false);
            defer a.free(recovered.wire);
            try verify(C, format, recovered.wire, &input);
            var observed = recovered.metrics;
            observed.retry_wire_differences += @intFromBool(!std.mem.eql(u8, baseline.wire, recovered.wire));
            totals.add(observed);
            if (observed.fixed_post_plan_wire_errors != 0 or observed.wrapper_body_progress_errors != 0) {
                std.debug.print("encode_failure_progress format={s} kind={s} quantum={d} ordinal={d} phase={s} allocation_bytes={d} matcher={d} raw_input={d} raw_output={d} outer_input={d} outer_output={d} pending_bits={d}\n", .{
                    @tagName(format),                    @tagName(kind),               quantum,                       ordinal,                        @tagName(recovered.evidence.phase), recovered.evidence.allocation_bytes,
                    recovered.evidence.matcher_position, recovered.evidence.raw_input, recovered.evidence.raw_output, recovered.evidence.outer_input, recovered.evidence.outer_output,    recovered.evidence.raw_pending_bits,
                });
            }
        }
    }
    return totals;
}

fn fixedGold(comptime C: type, comptime E: type, comptime format: Format, gold: []const u8) !Metrics {
    const script: Script = .{ .ends = &.{ 3, 6 }, .boundaries = &.{.partial_flush} };
    var totals: Metrics = .{};
    for ([_]usize{ 1, 3 }) |quantum| {
        const baseline = try execute(E, format, .fixed, "abcXYZ", script, quantum, null, true);
        defer a.free(baseline.wire);
        try std.testing.expectEqualSlices(u8, gold, baseline.wire);
        for (0..baseline.allocation_calls) |ordinal| {
            const recovered = try execute(E, format, .fixed, "abcXYZ", script, quantum, ordinal, false);
            defer a.free(recovered.wire);
            // Six distinct literals have no alternative match parse. This
            // local audited fixture retains exact bits even after retry;
            // the general moving-allocation matrix makes no such claim.
            try std.testing.expectEqualSlices(u8, gold, recovered.wire);
            try std.testing.expect(recovered.metrics.partial_bit_boundaries != 0);
            try verify(C, format, recovered.wire, "abcXYZ");
            totals.add(recovered.metrics);
        }
    }
    return totals;
}

fn growthSweep(comptime C: type, comptime E: type, comptime format: Format) !Metrics {
    var input: [1537]u8 = undefined;
    var random: u32 = 0x21573ab9;
    for (&input) |*byte| {
        random ^= random << 13;
        random ^= random >> 17;
        random ^= random << 5;
        byte.* = @truncate(random);
    }
    // Two direct 512-byte blocks leave one buffered byte. Partial flush clears
    // its length but retains capacity. The final exact-size 512-byte feed must
    // buffer again, forcing a real growth of that smaller retained allocation.
    const script: Script = .{ .ends = &.{ 1025, 1537 }, .boundaries = &.{.partial_flush} };
    const reference = try executeWithBlock(E, format, .fixed, &input, script, 4096, null, true, 512);
    defer a.free(reference.wire);
    var totals: Metrics = .{};
    for ([_]usize{ 17, 4096 }) |quantum| {
        const baseline = try executeWithBlock(E, format, .fixed, &input, script, quantum, null, false, 512);
        defer a.free(baseline.wire);
        try std.testing.expectEqualSlices(u8, reference.wire, baseline.wire);
        try verify(C, format, baseline.wire, &input);
        try std.testing.expect(baseline.moves > 0);
        const growth = baseline.growth orelse return error.TestUnexpectedResult;
        try std.testing.expect(growth.old_bytes > 0 and growth.new_bytes > growth.old_bytes);
        try std.testing.expect(growth.live_before >= growth.old_bytes);
        try std.testing.expectEqual(growth.live_before + growth.new_bytes, growth.live_during);
        totals.moving_growths += baseline.moves;
        for (0..baseline.allocation_calls) |ordinal| {
            const recovered = try executeWithBlock(E, format, .fixed, &input, script, quantum, ordinal, false, 512);
            defer a.free(recovered.wire);
            try verify(C, format, recovered.wire, &input);
            var metrics = recovered.metrics;
            metrics.retry_wire_differences += @intFromBool(!std.mem.eql(u8, baseline.wire, recovered.wire));
            totals.add(metrics);
        }
        std.debug.print("encode_failure_progress real_growth format={s} input={d} block=512 quantum={d} moves={d} old_bytes={d} new_bytes={d} live_before={d} live_during={d}\n", .{
            @tagName(format), input.len, quantum, baseline.moves, growth.old_bytes, growth.new_bytes, growth.live_before, growth.live_during,
        });
    }
    return totals;
}

pub fn run(comptime C: type) !void {
    var totals: Metrics = .{};
    inline for (.{
        .{ C.RawDeflateIncrementalFixedEncoder, Format.raw, Kind.fixed },
        .{ C.RawDeflateIncrementalBestEncoder, Format.raw, Kind.best },
        .{ C.ZlibIncrementalFixedEncoder, Format.zlib, Kind.fixed },
        .{ C.ZlibIncrementalBestEncoder, Format.zlib, Kind.best },
        .{ C.GzipIncrementalFixedEncoder, Format.gzip, Kind.fixed },
        .{ C.GzipIncrementalBestEncoder, Format.gzip, Kind.best },
    }) |case| totals.add(try sweep(C, case[0], case[1], case[2]));
    totals.add(try growthSweep(C, C.RawDeflateIncrementalFixedEncoder, .raw));
    totals.add(try growthSweep(C, C.GzipIncrementalFixedEncoder, .gzip));
    // Existing audited libz 1.2.11 Z_FIXED/partial-flush gold, not generated by
    // this test's current producer. Wrapper checksums are included verbatim.
    const raw = "\x4a\x4c\x4a\x06\x08\xb0\x88\xc8\x28\x00";
    const zlib = "\x78\x01" ++ raw ++ "\x07\xd6\x02\x32";
    const gzip = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x04\x03" ++ raw ++ "\x63\x20\x63\x3a\x06\x00\x00\x00";
    totals.add(try fixedGold(C, C.RawDeflateIncrementalFixedEncoder, .raw, raw));
    totals.add(try fixedGold(C, C.ZlibIncrementalFixedEncoder, .zlib, zlib));
    totals.add(try fixedGold(C, C.GzipIncrementalFixedEncoder, .gzip, gzip));
    try std.testing.expect(totals.fixed_post_plan_wire_errors > 0);
    try std.testing.expect(totals.wrapper_body_progress_errors > 0);
    try std.testing.expect(totals.committed_input_errors > 0 and totals.committed_output_errors > 0);
    try std.testing.expect(totals.moving_growths > 0);
    std.debug.print("encode_failure_progress failures={d} input_delta_errors={d} output_delta_errors={d} fixed_post_plan_wire_errors={d} wrapper_body_progress_errors={d} partial_bit_boundaries={d} retry_wire_differences={d} moving_growths={d}\n", .{
        totals.failures,                     totals.committed_input_errors, totals.committed_output_errors, totals.fixed_post_plan_wire_errors,
        totals.wrapper_body_progress_errors, totals.partial_bit_boundaries, totals.retry_wire_differences,  totals.moving_growths,
    });
}
