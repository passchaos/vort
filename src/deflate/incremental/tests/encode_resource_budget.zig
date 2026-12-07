//! Public six-encoder quota/measurement matrix. Stable leases include all eight
//! raw capacities, wrapper pending and real moving-growth coexistence. Caller
//! output collectors are independent. OOM ordinal sweeps live in the other
//! worker's tests; this file exercises policy admission and recoverable quotas.
const std = @import("std");
const h = @import("encode_resource_budget_helpers.zig");
const aliases = @import("encode_resource_budget_aliases.zig");
const clones = @import("encode_resource_budget_clones.zig");

pub fn run(comptime C: type) !void {
    inline for (.{
        .{ C.RawDeflateIncrementalFixedEncoder, h.Kind.raw, "raw-fixed" },
        .{ C.RawDeflateIncrementalBestEncoder, h.Kind.raw, "raw-best" },
        .{ C.ZlibIncrementalFixedEncoder, h.Kind.zlib, "zlib-fixed" },
        .{ C.ZlibIncrementalBestEncoder, h.Kind.zlib, "zlib-best" },
        .{ C.GzipIncrementalFixedEncoder, h.Kind.gzip, "gzip-fixed" },
        .{ C.GzipIncrementalBestEncoder, h.Kind.gzip, "gzip-best" },
    }) |spec| {
        try completeWire(C, spec[0], spec[1], spec[2]);
        try coldQuota(C, spec[0], spec[1], spec[2]);
        try lateProfile(C, spec[0], spec[1], spec[2]);
        try warmGating(C, spec[0], spec[1], spec[2]);
        try mutablePolicy(C, spec[0], spec[1]);
        try aliases.run(C, spec[0], spec[1]);
        try clones.run(C, spec[0], spec[1]);
    }
}

fn lateProfile(comptime C: type, comptime E: type, comptime kind: h.Kind, label: []const u8) !void {
    var tracker: h.Tracker = .{};
    var encoder = try h.init(C, E, kind, tracker.allocator(), null, null);
    var alive = true;
    defer if (alive) encoder.deinit();
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(h.a);
    try h.feed(&encoder, h.payload[0..211], &wire, 17, 7, &tracker, null);
    const retained_before = h.Spans.collect(&encoder).bytes();
    try std.testing.expectEqual(retained_before, tracker.live);
    try std.testing.expectEqualDeep(h.shared.Snapshot{}, encoder.memorySnapshot());
    var profile: C.EncodeMemoryProfile = .{};
    h.setPolicy(&encoder, null, &profile);
    // An observer enabled now measures existing capacity plus future work;
    // it does not fabricate the unobserved earlier transient peak.
    tracker.beginMeasurement();
    _ = try h.step(&encoder, "", &.{}, &tracker, &profile);
    try std.testing.expectEqual(retained_before + h.shared.control_bytes, tracker.live);
    try h.measure(&encoder, &tracker, &profile, true);
    try h.feed(&encoder, h.payload[211..], &wire, 17, 7, &tracker, &profile);
    try h.finish(&encoder, &wire, 7, &tracker, &profile);
    try h.decoded(C, kind, wire.items, h.payload, if (kind == .gzip) "" else h.dictionary);
    std.debug.print("deflate_stream_budget stage=late-profile corpus={s} existing_capacity={d} actual_peak={d} live={d}\n", .{ label, retained_before, tracker.peak, tracker.live });
    encoder.deinit();
    alive = false;
    try tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
}

fn scripted(comptime C: type, encoder: anytype, comptime kind: h.Kind, wire: *std.ArrayList(u8), input_q: usize, output_q: usize, tracker: *const h.Tracker, profile: ?*h.shared.EncodeMemoryProfile) !void {
    try h.feed(encoder, h.payload[0..512], wire, input_q, output_q, tracker, profile);
    encoder.partialFlush();
    try h.drain(encoder, wire, output_q, false, tracker, profile);
    try h.feed(encoder, h.payload[512..1024], wire, input_q, output_q, tracker, profile);
    if (@TypeOf(encoder.*).supports_runtime_params) {
        try encoder.requestParams(.{ .level = 0 });
        try h.drain(encoder, wire, output_q, false, tracker, profile);
        try std.testing.expect(h.rawOf(encoder).options.compression.memory_profile == profile);
        if (@hasField(@TypeOf(encoder.*), "raw")) try std.testing.expect(encoder.options.raw.compression.memory_profile == profile);
    }
    try h.feed(encoder, h.payload[1024..1536], wire, input_q, output_q, tracker, profile);
    encoder.flush();
    try h.drain(encoder, wire, output_q, false, tracker, profile);
    try h.feed(encoder, h.payload[1536..], wire, input_q, output_q, tracker, profile);
    encoder.fullFlush();
    try h.drain(encoder, wire, output_q, false, tracker, profile);
    try h.finish(encoder, wire, output_q, tracker, profile);
    const first_end = wire.items.len;
    try h.decoded(C, kind, wire.items, h.payload, if (kind == .gzip) "" else h.dictionary);
    const live_before = tracker.live;
    if (kind == .raw) {
        encoder.resetWithOptions(try h.options(C, @TypeOf(encoder.*), null, profile));
        encoder.resetDictionary(h.next_dictionary);
    } else if (kind == .zlib) {
        var options = try h.options(C, @TypeOf(encoder.*), null, profile);
        options.raw.block_len = 113;
        try encoder.nextStreamExactSize(options, h.next_dictionary, h.suffix.len);
    } else {
        var options = try h.options(C, @TypeOf(encoder.*), null, profile);
        options.raw.block_len = 113;
        options.header.filename = "budget-next.bin";
        try encoder.nextMemberExactSizeWithOptions(options, h.suffix.len);
    }
    try std.testing.expectEqual(live_before, tracker.live);
    try h.measure(encoder, tracker, profile, true);
    try h.feed(encoder, h.suffix, wire, input_q, output_q, tracker, profile);
    try h.finish(encoder, wire, output_q, tracker, profile);
    try h.decoded(C, kind, wire.items[first_end..], h.suffix, if (kind == .gzip) "" else h.next_dictionary);
}

fn completeWire(comptime C: type, comptime E: type, comptime kind: h.Kind, label: []const u8) !void {
    var baseline_tracker: h.Tracker = .{};
    var baseline = try h.init(C, E, kind, baseline_tracker.allocator(), null, null);
    var baseline_alive = true;
    defer if (baseline_alive) baseline.deinit();
    try h.seedAll(&baseline);
    var default_wire: std.ArrayList(u8) = .empty;
    defer default_wire.deinit(h.a);
    try scripted(C, &baseline, kind, &default_wire, 17, 7, &baseline_tracker, null);
    try std.testing.expect(!baseline.memorySnapshot().available);
    baseline.deinit();
    baseline_alive = false;
    try baseline_tracker.balanced();

    inline for (.{ .{ @as(usize, 1), @as(usize, 1) }, .{ @as(usize, 31), @as(usize, 251) } }) |quanta| {
        var tracker: h.Tracker = .{};
        var profile: C.EncodeMemoryProfile = .{};
        var encoder = try h.init(C, E, kind, tracker.allocator(), null, &profile);
        var alive = true;
        defer if (alive) encoder.deinit();
        try h.seedAll(&encoder);
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(h.a);
        try scripted(C, &encoder, kind, &wire, quanta[0], quanta[1], &tracker, &profile);
        try std.testing.expectEqualSlices(u8, default_wire.items, wire.items);
        try std.testing.expect(tracker.moving_refusals > 0);
        try std.testing.expect(tracker.peak >= tracker.live);
        std.debug.print("deflate_stream_budget stage=wire corpus={s} input_q={d} output_q={d} peak={d} retained_live={d} moving_growths={d} wire_bytes={d}\n", .{ label, quanta[0], quanta[1], tracker.peak, tracker.live, tracker.moving_refusals, wire.items.len });
        const done_live = tracker.live;
        encoder.reset();
        try std.testing.expectEqual(done_live, tracker.live);
        try h.measure(&encoder, &tracker, &profile, true);
        encoder.deinit();
        alive = false;
        try tracker.balanced();
        try std.testing.expectEqual(@as(usize, 0), profile.live_requested_bytes);
    }
}

/// Preserve a committed prefix from a failed detailed step. A caller resends
/// only remaining input and retains already-written output during quota retry.
fn simpleUntilFailure(encoder: anytype, wire: *std.ArrayList(u8), tracker: *const h.Tracker, profile: *h.shared.EncodeMemoryProfile) !?anyerror {
    var output: [11]u8 = undefined;
    var offset: usize = 0;
    var finishing = false;
    for (0..65536) |_| {
        if (!finishing and offset == h.payload.len) {
            encoder.finish();
            finishing = true;
        }
        const input = if (finishing) "" else h.payload[offset..@min(h.payload.len, offset + 13)];
        const before = encoder.snapshot();
        switch (encoder.stepDetailed(input, &output)) {
            .result => |result| {
                try h.progress(encoder, before, result.progress, input.len, output.len);
                offset += result.progress.input_read;
                try wire.appendSlice(h.a, output[0..result.progress.output_written]);
                try h.measure(encoder, tracker, profile, true);
                if (result.status == .done) return null;
                try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
            },
            .failure => |failed| {
                try h.progress(encoder, before, failed.progress, input.len, output.len);
                try wire.appendSlice(h.a, output[0..failed.progress.output_written]);
                try h.measure(encoder, tracker, profile, true);
                return @as(?anyerror, failed.err);
            },
        }
    }
    return error.TestUnexpectedResult;
}

fn coldQuota(comptime C: type, comptime E: type, comptime kind: h.Kind, label: []const u8) !void {
    var unlimited_tracker: h.Tracker = .{};
    var unlimited_profile: C.EncodeMemoryProfile = .{};
    var unlimited = try h.init(C, E, kind, unlimited_tracker.allocator(), null, &unlimited_profile);
    defer unlimited.deinit();
    try h.seedAll(&unlimited);
    var reference: std.ArrayList(u8) = .empty;
    defer reference.deinit(h.a);
    try std.testing.expect((try simpleUntilFailure(&unlimited, &reference, &unlimited_tracker, &unlimited_profile)) == null);
    const peak = unlimited_profile.peak_requested_bytes;
    try std.testing.expect(peak > h.shared.control_bytes);
    var exact_tracker: h.Tracker = .{};
    var exact_profile: C.EncodeMemoryProfile = .{};
    var exact = try h.init(C, E, kind, exact_tracker.allocator(), peak, &exact_profile);
    var exact_alive = true;
    defer if (exact_alive) exact.deinit();
    try h.seedAll(&exact);
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(h.a);
    try std.testing.expect((try simpleUntilFailure(&exact, &wire, &exact_tracker, &exact_profile)) == null);
    try std.testing.expectEqualSlices(u8, reference.items, wire.items);
    try std.testing.expectEqual(peak, exact_profile.peak_requested_bytes);
    exact.deinit();
    exact_alive = false;
    try exact_tracker.balanced();

    var retry_tracker: h.Tracker = .{};
    var retry_profile: C.EncodeMemoryProfile = .{};
    var retry = try h.init(C, E, kind, retry_tracker.allocator(), peak - 1, &retry_profile);
    var retry_alive = true;
    defer if (retry_alive) retry.deinit();
    try h.seedAll(&retry);
    var retry_wire: std.ArrayList(u8) = .empty;
    defer retry_wire.deinit(h.a);
    const failed = (try simpleUntilFailure(&retry, &retry_wire, &retry_tracker, &retry_profile)) orelse return error.TestUnexpectedResult;
    try std.testing.expect(failed == error.WorkingMemoryLimitExceeded);
    try std.testing.expect(retry_profile.peak_requested_bytes <= peak - 1);
    const accepted = @as(usize, @intCast(retry.snapshot().input_read));
    h.setPolicy(&retry, null, &retry_profile);
    if (!retry.snapshot().finishing) try h.feed(&retry, h.payload[accepted..], &retry_wire, 13, 11, &retry_tracker, &retry_profile);
    try h.finish(&retry, &retry_wire, 11, &retry_tracker, &retry_profile);
    try std.testing.expectEqualSlices(u8, reference.items, retry_wire.items);
    try h.decoded(C, kind, retry_wire.items, h.payload, if (kind == .gzip) "" else h.dictionary);
    std.debug.print("deflate_stream_budget stage=exact-and-retry corpus={s} actual_peak={d} failed_call_accepted_total={d}\n", .{ label, peak, accepted });
    retry.deinit();
    retry_alive = false;
    try retry_tracker.balanced();
}

fn warmGating(comptime C: type, comptime E: type, comptime kind: h.Kind, label: []const u8) !void {
    var tracker: h.Tracker = .{};
    var profile: C.EncodeMemoryProfile = .{};
    var encoder = try h.init(C, E, kind, tracker.allocator(), null, &profile);
    defer encoder.deinit();
    try h.seedAll(&encoder);
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(h.a);
    try h.feed(&encoder, h.payload[0..211], &prefix, 17, 7, &tracker, &profile);
    encoder.flush();
    const pending = encoder.stepDetailed("", &.{});
    switch (pending) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    const raw = h.rawOf(&encoder);
    try std.testing.expect(encoder.snapshot().pending_output > 0 or raw.pending.items.len > raw.pending_offset);
    const live = tracker.live;
    h.setPolicy(&encoder, live - 1, &profile);
    var saved = try h.Saved.init(&encoder);
    defer saved.deinit();
    const allocations = tracker.allocations;
    var output: [31]u8 = @splat(0xd7);
    switch (encoder.stepDetailed("", &output)) {
        .result => return error.TestUnexpectedResult,
        .failure => |failed| {
            try std.testing.expect(failed.err == error.WorkingMemoryLimitExceeded);
            try std.testing.expectEqualDeep(h.core.Progress{}, failed.progress);
        },
    }
    try saved.unchanged(&encoder);
    try std.testing.expectEqual(allocations, tracker.allocations);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xd7), byte);
    h.setPolicy(&encoder, null, &profile);
    try h.drain(&encoder, &prefix, 7, false, &tracker, &profile);
    try h.feed(&encoder, h.payload[211..], &prefix, 17, 7, &tracker, &profile);
    try h.finish(&encoder, &prefix, 7, &tracker, &profile);
    try h.decoded(C, kind, prefix.items, h.payload, if (kind == .gzip) "" else h.dictionary);
    std.debug.print("deflate_stream_budget stage=warm-gate corpus={s} lower_cap={d} retained_live={d} zero_progress=true\n", .{ label, live - 1, live });
}

fn mutablePolicy(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    if (!@hasField(E, "raw")) return;
    var tracker: h.Tracker = .{};
    var p: C.EncodeMemoryProfile = .{};
    var q: C.EncodeMemoryProfile = .{};
    var encoder = try h.init(C, E, kind, tracker.allocator(), null, &p);
    defer encoder.deinit();
    try h.seedAll(&encoder);
    _ = try h.step(&encoder, "", &.{}, &tracker, &p);
    const cap = tracker.live * 4;
    h.setOptionsPolicy(&encoder.raw.options, cap, &q);
    const first = encoder.stepDetailed("", &.{});
    switch (first) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    try std.testing.expectEqual(cap, encoder.options.raw.compression.max_total_working_memory.?);
    try std.testing.expect(encoder.options.raw.compression.memory_profile == &q);
    try h.measure(&encoder, &tracker, &q, false);
    h.setOptionsPolicy(&encoder.options, cap + 4096, &p);
    const second = encoder.stepDetailed("", &.{});
    switch (second) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    try std.testing.expectEqual(cap + 4096, encoder.raw.options.compression.max_total_working_memory.?);
    try std.testing.expect(encoder.raw.options.compression.memory_profile == &p);
    h.setOptionsPolicy(&encoder.raw.options, cap + 8192, &p);
    h.setOptionsPolicy(&encoder.options, cap + 12288, &p);
    var saved = try h.Saved.init(&encoder);
    defer saved.deinit();
    switch (encoder.stepDetailed("", &.{})) {
        .result => return error.TestUnexpectedResult,
        .failure => |failed| {
            try std.testing.expect(failed.err == error.InvalidBlockPlan);
            try std.testing.expectEqualDeep(h.core.Progress{}, failed.progress);
        },
    }
    try saved.unchanged(&encoder);
    h.setPolicy(&encoder, null, &p);
    const recovered = encoder.stepDetailed("", &.{});
    switch (recovered) {
        .result => {},
        .failure => |failed| return failed.err,
    }
}
