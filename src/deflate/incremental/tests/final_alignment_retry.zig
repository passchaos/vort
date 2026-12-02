//! Fail the actual final-byte allocation after BFINAL publication, once.
const std = @import("std");
const core = @import("../../../core.zig");
const checksum = @import("../../../checksum.zig");
const a = std.testing.allocator;
const Format = enum { raw, zlib, gzip };
const Kind = enum { fixed, best };
const raw_gold = "\x4b\x4c\x4a\x06\x00";
const zlib_gold = "\x78\x01" ++ raw_gold ++ "\x02\x4d\x01\x27";
const gzip_gold = "\x1f\x8b\x08\x00\x00\x00\x00\x00\x04\x03" ++ raw_gold ++ "\xc2\x41\x24\x35\x03\x00\x00\x00";

const Tail = struct {
    eligible: bool = false,
    live_before: usize = 0,
    peak_before: usize = 0,
    request_bytes: usize = 0,
    ordinal: usize = 0,
    bits: u3 = 0,
    pending: [8]u8 = @splat(0),
    pending_len: usize = 0,
};

const Heap = struct {
    live: usize = 0,
    peak: usize = 0,
    calls: usize = 0,
    tail_requests: usize = 0,
    physical_failures: usize = 0,
    arm: bool = false,
    inspect: ?*const fn (*anyopaque) Tail = null,
    context: ?*anyopaque = null,
    first_tail: ?Tail = null,

    fn allocator(self: *Heap) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Heap = @ptrCast(@alignCast(ctx));
        const ordinal = self.calls;
        self.calls += 1;
        if (self.inspect) |inspect| {
            var tail = inspect(self.context.?);
            if (tail.eligible) {
                tail.live_before = self.live;
                tail.peak_before = self.peak;
                tail.request_bytes = len;
                tail.ordinal = ordinal;
                self.tail_requests += 1;
                if (self.first_tail == null) self.first_tail = tail;
                if (self.arm and self.physical_failures == 0) {
                    self.physical_failures = 1;
                    return null;
                }
            }
        }
        const bytes = a.rawAlloc(len, alignment, ra) orelse return null;
        self.live += len;
        self.peak = @max(self.peak, self.live);
        return bytes;
    }
    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }
    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }
    fn free(ctx: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Heap = @ptrCast(@alignCast(ctx));
        self.live -= bytes.len;
        @memset(bytes, 0xde);
        a.rawFree(bytes, alignment, ra);
    }
};

fn rawOf(comptime E: type, encoder: *E) if (@hasField(E, "raw")) @TypeOf(&encoder.raw) else *E {
    return if (@hasField(E, "raw")) &encoder.raw else encoder;
}

fn Probe(comptime E: type) type {
    return struct {
        fn read(ctx: *anyopaque) Tail {
            const encoder: *E = @ptrCast(@alignCast(ctx));
            const raw = rawOf(E, encoder);
            var tail: Tail = .{
                .eligible = raw.final_block_written and !raw.final_written and raw.state.bit_index != 0,
                .bits = raw.state.bit_index,
            };
            if (tail.eligible) {
                tail.pending_len = raw.pending.items.len - raw.pending_offset;
                std.debug.assert(tail.pending_len <= tail.pending.len);
                @memcpy(tail.pending[0..tail.pending_len], raw.pending.items[raw.pending_offset..]);
            }
            // Do not call memorySnapshot here: a tracked allocator can hold
            // its ledger lock while delegating this physical allocation.
            return tail;
        }
    };
}

fn configured(comptime E: type, limit: ?usize, profile: anytype) E.Options {
    var options: E.Options = .{};
    if (@hasField(E.Options, "raw")) {
        options.raw.block_len = 32;
        options.raw.compression.parser = .hash;
        options.raw.compression.max_total_working_memory = limit;
        options.raw.compression.memory_profile = profile;
    } else {
        options.block_len = 32;
        options.compression.parser = .hash;
        options.compression.max_total_working_memory = limit;
        options.compression.memory_profile = profile;
    }
    return options;
}

fn liftLimit(comptime E: type, encoder: *E) void {
    if (@hasField(E.Options, "raw")) {
        encoder.options.raw.compression.max_total_working_memory = null;
        encoder.raw.options.compression.max_total_working_memory = null;
    } else encoder.options.compression.max_total_working_memory = null;
}

const Call = struct { status: core.StepResult.Status, failure: ?anyerror = null, progress: core.Progress };

fn call(comptime E: type, encoder: *E, offered: []const u8, quantum: usize, wire: *std.ArrayList(u8)) !Call {
    var guarded: [64]u8 = @splat(0xa5);
    const output = guarded[16..][0..quantum];
    const before = encoder.snapshot();
    var result: Call = undefined;
    switch (encoder.stepDetailed(offered, output)) {
        .result => |value| result = .{ .status = value.status, .progress = value.progress },
        .failure => |value| result = .{ .status = .need_output, .failure = value.err, .progress = value.progress },
    }
    const after = encoder.snapshot();
    try std.testing.expect(result.progress.input_read <= offered.len and result.progress.output_written <= output.len);
    try std.testing.expectEqual(core.stream_count.fromLocal(result.progress.input_read), after.input_read - before.input_read);
    try std.testing.expectEqual(core.stream_count.fromLocal(result.progress.output_written), after.output_written - before.output_written);
    for (guarded[0..16]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    for (guarded[16 + quantum ..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    for (output[result.progress.output_written..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    try wire.appendSlice(a, output[0..result.progress.output_written]);
    try std.testing.expectEqual(core.stream_count.fromLocal(wire.items.len), after.output_written);
    return result;
}

fn feed(comptime E: type, encoder: *E, quantum: usize, wire: *std.ArrayList(u8)) !void {
    var consumed: usize = 0;
    for (0..64) |_| {
        if (consumed == 3) break;
        const result = try call(E, encoder, "abc"[consumed..], quantum, wire);
        try std.testing.expect(result.failure == null and result.status != .done);
        consumed += result.progress.input_read;
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    try std.testing.expectEqual(@as(usize, 3), consumed);
    try std.testing.expectEqual(@as(core.StreamCount, 3), encoder.snapshot().input_read);
    try std.testing.expect(!rawOf(E, encoder).final_block_written);
}

fn finishEmpty(comptime E: type, encoder: *E, quantum: usize, wire: *std.ArrayList(u8)) !void {
    for (0..64) |_| {
        const result = try call(E, encoder, "", quantum, wire);
        try std.testing.expect(result.failure == null);
        try std.testing.expectEqual(@as(usize, 0), result.progress.input_read);
        if (result.status == .done) return;
        try std.testing.expect(result.status == .need_output and result.progress.output_written != 0);
    }
    return error.TestUnexpectedResult;
}

fn preservedTail(comptime E: type, encoder: *E) !void {
    const raw = rawOf(E, encoder);
    try std.testing.expect(raw.final_block_written and !raw.final_written);
    try std.testing.expectEqual(@as(u3, 2), raw.state.bit_index);
    try std.testing.expectEqualSlices(u8, raw_gold[0..4], raw.pending.items[raw.pending_offset..]);
    try std.testing.expectEqual(@as(core.StreamCount, 3), raw.snapshot().input_read);
}

fn verify(comptime C: type, comptime E: type, comptime format: Format, encoder: *E, wire: []const u8) !void {
    const gold = switch (format) {
        .raw => raw_gold,
        .zlib => zlib_gold,
        .gzip => gzip_gold,
    };
    try std.testing.expectEqualSlices(u8, gold, wire);
    try std.testing.expectEqual(@as(core.StreamCount, 3), encoder.snapshot().input_read);
    try std.testing.expectEqual(core.stream_count.fromLocal(wire.len), encoder.snapshot().output_written);
    try std.testing.expectEqual(@as(core.StreamCount, 5), rawOf(E, encoder).snapshot().output_written);
    const decoded = switch (format) {
        .raw => try C.decodeRawAutoAlloc(a, wire),
        .zlib => try C.decodeZlibAlloc(a, wire),
        .gzip => try C.decodeGzipAlloc(a, wire),
    };
    defer a.free(decoded);
    try std.testing.expectEqualSlices(u8, "abc", decoded);
    if (format == .zlib) try std.testing.expectEqual(checksum.adler32("abc"), std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .big));
    if (format == .gzip) {
        try std.testing.expectEqual(checksum.crc32("abc"), std.mem.readInt(u32, wire[wire.len - 8 ..][0..4], .little));
        try std.testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, wire[wire.len - 4 ..][0..4], .little));
    }
    const raw_wire = switch (format) {
        .raw => wire,
        .zlib => wire[2 .. wire.len - 4],
        .gzip => wire[10 .. wire.len - 8],
    };
    const Decoder = C.RawDeflateIncrementalFixedLiteralDecoder;
    var history: [Decoder.required_history_len]u8 = undefined;
    var decoder = try Decoder.initWithHistory(.{}, &history);
    var plain: [3]u8 = undefined;
    var consumed: usize = 0;
    var produced: usize = 0;
    var done = false;
    for (0..16) |_| {
        const result = try decoder.step(raw_wire[consumed..], plain[produced..]);
        consumed += result.progress.input_read;
        produced += result.progress.output_written;
        if (result.status == .done) {
            done = true;
            break;
        }
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    try std.testing.expect(done);
    try std.testing.expectEqual(raw_wire.len, consumed);
    try std.testing.expectEqual(@as(usize, 3), produced);
    try std.testing.expectEqualSlices(u8, "abc", &plain);
    try decoder.finish();
}

fn physical(comptime C: type, comptime E: type, comptime format: Format, quantum: usize) !void {
    var heap: Heap = .{ .arm = true };
    {
        var encoder = E.initExactSize(heap.allocator(), configured(E, null, @as(?*C.EncodeMemoryProfile, null)), 3);
        defer encoder.deinit();
        heap.inspect = &Probe(E).read;
        heap.context = &encoder;
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(a);
        try feed(E, &encoder, quantum, &wire);
        const delivered = try a.dupe(u8, wire.items);
        defer a.free(delivered);
        encoder.finish();
        const failure = try call(E, &encoder, "", quantum, &wire);
        try std.testing.expectEqual(@as(?anyerror, error.OutOfMemory), failure.failure);
        try std.testing.expectEqualDeep(core.Progress{}, failure.progress);
        try std.testing.expectEqualSlices(u8, delivered, wire.items);
        try preservedTail(E, &encoder);
        try std.testing.expectEqual(@as(usize, 1), heap.physical_failures);
        const captured = heap.first_tail orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u3, 2), captured.bits);
        try std.testing.expectEqualSlices(u8, raw_gold[0..4], captured.pending[0..captured.pending_len]);
        heap.arm = false;
        try finishEmpty(E, &encoder, quantum, &wire);
        try verify(C, E, format, &encoder, wire.items);
        // Reset must invalidate the final-block witness. Reuse remains valid
        // without requiring another cold tail allocation from warmed buffers.
        encoder.reset();
        try std.testing.expect(!rawOf(E, &encoder).final_block_written);
        wire.clearRetainingCapacity();
        try feed(E, &encoder, quantum, &wire);
        encoder.finish();
        try finishEmpty(E, &encoder, quantum, &wire);
        try verify(C, E, format, &encoder, wire.items);
        std.debug.print("final_alignment_retry physical format={s} quantum={d} tail_ordinal={d} tail_request={d} pending_prefix={d} bits={d}\n", .{
            @tagName(format), quantum, captured.ordinal, captured.request_bytes, captured.pending_len, captured.bits,
        });
    }
    try std.testing.expectEqual(@as(usize, 0), heap.live);
}

fn measuredTail(comptime C: type, comptime E: type, comptime format: Format) !Tail {
    var heap: Heap = .{};
    var profile: C.EncodeMemoryProfile = .{};
    {
        var encoder = E.initExactSize(heap.allocator(), configured(E, null, &profile), 3);
        defer encoder.deinit();
        heap.inspect = &Probe(E).read;
        heap.context = &encoder;
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(a);
        try feed(E, &encoder, 3, &wire);
        encoder.finish();
        try finishEmpty(E, &encoder, 3, &wire);
        try verify(C, E, format, &encoder, wire.items);
    }
    try std.testing.expectEqual(@as(usize, 0), heap.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    const captured = heap.first_tail orelse return error.TestUnexpectedResult;
    return captured;
}

fn quota(comptime C: type, comptime E: type, comptime format: Format, comptime kind: Kind) !void {
    const measured = try measuredTail(C, E, format);
    if (measured.peak_before > measured.live_before) {
        // A constant cap cannot allow an earlier larger transient and reject
        // this tail. Physical tests still cover these Best configurations.
        if (kind == .fixed) return error.TestUnexpectedResult;
        std.debug.print("final_alignment_retry quota_not_isolated format={s} earlier_peak={d} tail_live={d}\n", .{ @tagName(format), measured.peak_before, measured.live_before });
        return;
    }
    var heap: Heap = .{};
    var profile: C.EncodeMemoryProfile = .{};
    {
        var encoder = E.initExactSize(heap.allocator(), configured(E, measured.live_before, &profile), 3);
        defer encoder.deinit();
        heap.inspect = &Probe(E).read;
        heap.context = &encoder;
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(a);
        try feed(E, &encoder, 3, &wire);
        const delivered = try a.dupe(u8, wire.items);
        defer a.free(delivered);
        encoder.finish();
        const failure = try call(E, &encoder, "", 3, &wire);
        try std.testing.expectEqual(@as(?anyerror, error.WorkingMemoryLimitExceeded), failure.failure);
        try std.testing.expectEqualDeep(core.Progress{}, failure.progress);
        try std.testing.expectEqualSlices(u8, delivered, wire.items);
        try preservedTail(E, &encoder);
        const snapshot = encoder.memorySnapshot();
        try std.testing.expect(snapshot.hit_limit and snapshot.last_failure_was_limit);
        try std.testing.expectEqual(@as(?usize, measured.live_before), snapshot.limit);
        try std.testing.expectEqual(heap.live, snapshot.live_requested_bytes);
        // Admission refused before delegating the target allocation. No
        // physical rejection or fabricated quota state produced this failure.
        try std.testing.expectEqual(@as(usize, 0), heap.physical_failures);
        try std.testing.expectEqual(@as(usize, 0), heap.tail_requests);
        liftLimit(E, &encoder);
        try finishEmpty(E, &encoder, 3, &wire);
        try verify(C, E, format, &encoder, wire.items);
        std.debug.print("final_alignment_retry quota format={s} kind={s} exact_limit={d} refused_tail_request={d}\n", .{
            @tagName(format), @tagName(kind), measured.live_before, measured.request_bytes,
        });
    }
    try std.testing.expectEqual(@as(usize, 0), heap.live);
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

pub fn run(comptime C: type) !void {
    inline for (.{
        .{ C.RawDeflateIncrementalFixedEncoder, Format.raw, Kind.fixed },
        .{ C.RawDeflateIncrementalBestEncoder, Format.raw, Kind.best },
        .{ C.ZlibIncrementalFixedEncoder, Format.zlib, Kind.fixed },
        .{ C.ZlibIncrementalBestEncoder, Format.zlib, Kind.best },
        .{ C.GzipIncrementalFixedEncoder, Format.gzip, Kind.fixed },
        .{ C.GzipIncrementalBestEncoder, Format.gzip, Kind.best },
    }) |spec| {
        for ([_]usize{ 1, 3 }) |quantum| try physical(C, spec[0], spec[1], quantum);
        try quota(C, spec[0], spec[1], spec[2]);
    }
}
