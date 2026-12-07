//! Ordinary clones have independent ledgers; explicitly tracked targets share
//! their caller authority and its aggregate observer, including the source's.
const std = @import("std");
const h = @import("encode_resource_budget_helpers.zig");

fn rejectConfiguredObserver(source: anytype, target: std.mem.Allocator, profile: *h.shared.EncodeMemoryProfile) !void {
    const E = @TypeOf(source.*);
    const raw = h.rawOf(source);
    const snapshot = source.snapshot();
    const raw_snapshot = raw.snapshot();
    const memory = source.memorySnapshot();
    const options_before = source.options;
    const raw_options = raw.options;
    const observed = profile.*;
    const allocator_vtable = source.allocator.vtable;
    const raw_vtable = raw.allocator.vtable;
    const base_vtable = if (raw.resources.base) |base| base.vtable else null;
    const applied = raw.resources.applied;
    const crc = if (@hasField(E, "crc")) source.crc else {};
    const adler = if (@hasField(E, "adler")) source.adler else {};
    const spans = h.Spans.collect(source);
    var copies: [9][]u8 = undefined;
    var copied: usize = 0;
    defer for (copies[0..copied]) |bytes| h.a.free(bytes);
    for (spans.values[0..spans.len]) |bytes| {
        copies[copied] = try h.a.dupe(u8, bytes);
        copied += 1;
    }
    if (source.cloneWithMemoryPolicy(target, null, profile)) |value| {
        var unexpected = value;
        unexpected.deinit();
        return error.TestUnexpectedResult;
    } else |err| try std.testing.expect(err == error.InvalidBlockPlan);
    try std.testing.expectEqualDeep(observed, profile.*);
    try std.testing.expectEqualDeep(snapshot, source.snapshot());
    try std.testing.expectEqualDeep(raw_snapshot, raw.snapshot());
    try std.testing.expectEqualDeep(memory, source.memorySnapshot());
    try std.testing.expectEqualDeep(options_before, source.options);
    try std.testing.expectEqualDeep(raw_options, raw.options);
    try std.testing.expectEqual(allocator_vtable, source.allocator.vtable);
    try std.testing.expectEqual(raw_vtable, raw.allocator.vtable);
    try std.testing.expectEqual(base_vtable, if (raw.resources.base) |base| base.vtable else null);
    try std.testing.expect(applied.eql(raw.resources.applied));
    if (@hasField(E, "crc")) try std.testing.expectEqualDeep(crc, source.crc);
    if (@hasField(E, "adler")) try std.testing.expectEqualDeep(adler, source.adler);
    const after = h.Spans.collect(source);
    try std.testing.expectEqual(spans.len, after.len);
    for (spans.values[0..spans.len], after.values[0..after.len], copies[0..copied]) |before, now, bytes| {
        try std.testing.expectEqual(before.len, now.len);
        if (before.len != 0) try std.testing.expectEqual(before.ptr, now.ptr);
        try std.testing.expectEqualSlices(u8, bytes, now);
    }
    // No whole-receiver byte comparison or allocator.ptr access: singleton
    // contexts deliberately leave ptr undefined, including an unbound base.
}

fn singletonDefinedness(comptime C: type, comptime E: type, comptime kind: h.Kind, singleton: std.mem.Allocator) !void {
    var p: C.EncodeMemoryProfile = .{};
    var source = try h.init(C, E, kind, singleton, null, &p);
    defer source.deinit();
    try std.testing.expectEqualDeep(h.shared.Snapshot{}, source.memorySnapshot());
    try rejectConfiguredObserver(&source, singleton, &p);
    var output: [32]u8 = undefined;
    switch (source.stepDetailed("singleton allocator regression", &output)) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    try std.testing.expect(p.available and source.memorySnapshot().available);
    // Define capacity spare before comparing heap bytes, without ever reading
    // a singleton's undefined allocator context. Logical contents stay intact.
    const raw = h.rawOf(&source);
    @memset(h.capacityBytes(raw.state.bytes)[std.mem.sliceAsBytes(raw.state.bytes.items).len..], 0x6b);
    inline for (.{ "plan_tokens", "plain", "history", "pending" }) |field| {
        const list = @field(raw, field);
        @memset(h.capacityBytes(list)[std.mem.sliceAsBytes(list.items).len..], 0x6b);
    }
    inline for (.{ "head", "head_epoch", "prev" }) |field| {
        const list = @field(raw.match_finder, field);
        @memset(h.capacityBytes(list)[std.mem.sliceAsBytes(list.items).len..], 0x6b);
    }
    if (@hasField(E, "raw")) @memset(h.capacityBytes(source.pending)[source.pending.items.len..], 0x6b);
    try rejectConfiguredObserver(&source, singleton, &p);

    var configured: C.EncodeMemoryProfile = .{};
    var unbound = try h.init(C, E, kind, singleton, null, &configured);
    defer unbound.deinit();
    var different_parent = try h.shared.Lease.init(h.a, null, &configured, 0);
    defer different_parent.deinit();
    const parent_before = different_parent.snapshot();
    try rejectConfiguredObserver(&unbound, different_parent.allocator(), &configured);
    try std.testing.expectEqualDeep(parent_before, different_parent.snapshot());
    try std.testing.expectEqualDeep(h.shared.Snapshot{}, unbound.memorySnapshot());
    std.debug.print("deflate_stream_budget stage=singleton-definedness type={s} unbound_same_P_rejected=true bound_same_P_rejected=true unbound_different_tracked_same_P_rejected=true allocator_ptr_not_inspected=true\n", .{@typeName(E)});
}

fn warm(comptime C: type, comptime E: type, comptime kind: h.Kind, tracker: *h.Tracker, profile: *C.EncodeMemoryProfile, prefix: ?*std.ArrayList(u8)) !E {
    var source = try h.init(C, E, kind, tracker.allocator(), null, profile);
    errdefer source.deinit();
    try h.seedAll(&source);
    var ignored: std.ArrayList(u8) = .empty;
    defer ignored.deinit(h.a);
    try h.feed(&source, h.payload[0..211], prefix orelse &ignored, 17, 7, tracker, profile);
    source.partialFlush();
    const result = source.stepDetailed("", &.{});
    switch (result) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    h.setPolicy(&source, tracker.peak * 4, profile);
    const bound = source.stepDetailed("", &.{});
    switch (bound) {
        .result => {},
        .failure => |failed| return failed.err,
    }
    try h.measure(&source, tracker, profile, true);
    return source;
}

fn independent(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    var source_tracker: h.Tracker = .{};
    var p: C.EncodeMemoryProfile = .{};
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(h.a);
    var source = try warm(C, E, kind, &source_tracker, &p, &prefix);
    var source_alive = true;
    defer if (source_alive) source.deinit();
    const observed = p;
    const source_snapshot = source.memorySnapshot();
    var target: h.Tracker = .{};
    var clone = try source.clone(target.allocator());
    var clone_alive = true;
    defer if (clone_alive) clone.deinit();
    try std.testing.expectEqual(source_snapshot.limit, clone.memorySnapshot().limit);
    try std.testing.expect(h.rawOf(&clone).options.compression.memory_profile == null);
    if (@hasField(E, "raw")) try std.testing.expect(clone.options.raw.compression.memory_profile == null);
    try h.measure(&clone, &target, null, true);
    try std.testing.expectEqualDeep(observed, p);
    try std.testing.expectEqualDeep(source_snapshot, source.memorySnapshot());
    var complete: std.ArrayList(u8) = .empty;
    defer complete.deinit(h.a);
    try complete.appendSlice(h.a, prefix.items);
    try h.drain(&clone, &complete, 31, false, &target, null);
    try h.feed(&clone, h.payload[211..], &complete, 13, 31, &target, null);
    try h.finish(&clone, &complete, 31, &target, null);
    try h.decoded(C, kind, complete.items, h.payload, if (kind == .gzip) "" else h.dictionary);
    try std.testing.expectEqualDeep(observed, p);
    try std.testing.expectEqualDeep(source_snapshot, source.memorySnapshot());
    clone.deinit();
    clone_alive = false;
    try target.balanced();

    // source.allocator remains the original ordinary caller. A clone using it
    // owns another stable control, without changing the source's observer.
    var same = try source.clone(source.allocator);
    try std.testing.expectEqualDeep(observed, p);
    try std.testing.expectEqual(source.memorySnapshot().live_requested_bytes + same.memorySnapshot().live_requested_bytes, source_tracker.live);
    same.deinit();
    try h.measure(&source, &source_tracker, &p, false);

    var measured_tracker: h.Tracker = .{};
    var q: C.EncodeMemoryProfile = .{};
    var measured = try source.cloneWithMemoryPolicy(measured_tracker.allocator(), null, &q);
    try h.measure(&measured, &measured_tracker, &q, true);
    const clone_peak = q.peak_requested_bytes;
    measured.deinit();
    try measured_tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), q.live_requested_bytes);
    try std.testing.expectEqualDeep(observed, p);

    var exact_tracker: h.Tracker = .{};
    q = .{};
    var exact = try source.cloneWithMemoryPolicy(exact_tracker.allocator(), clone_peak, &q);
    try h.measure(&exact, &exact_tracker, &q, true);
    exact.deinit();
    try exact_tracker.balanced();
    var denied_tracker: h.Tracker = .{};
    q = .{};
    if (source.cloneWithMemoryPolicy(denied_tracker.allocator(), clone_peak - 1, &q)) |value| {
        var unexpected = value;
        unexpected.deinit();
        return error.TestUnexpectedResult;
    } else |err| try std.testing.expect(err == error.WorkingMemoryLimitExceeded);
    try denied_tracker.balanced();
    try std.testing.expectEqualDeep(observed, p);
    try std.testing.expectEqualDeep(source_snapshot, source.memorySnapshot());
    source.deinit();
    source_alive = false;
    try source_tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), p.live_requested_bytes);
}

fn trackedParents(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    var tracker: h.Tracker = .{};
    var p: C.EncodeMemoryProfile = .{};
    var parent = try h.shared.Lease.init(tracker.allocator(), null, &p, 0);
    var parent_alive = true;
    defer if (parent_alive) parent.deinit();
    var source = try h.init(C, E, kind, parent.allocator(), null, null);
    var source_alive = true;
    defer if (source_alive) source.deinit();
    try h.seedAll(&source);
    _ = try h.step(&source, "", &.{}, &tracker, &p);
    const cap = tracker.live * 8;
    try parent.setLimit(cap);
    const source_live = tracker.live;
    var same = try source.clone(source.allocator);
    try std.testing.expectEqual(cap, same.memorySnapshot().limit.?);
    try std.testing.expectEqual(tracker.live, p.live_requested_bytes);
    try std.testing.expectEqual(tracker.live, source.memorySnapshot().live_requested_bytes);
    try std.testing.expectEqual(tracker.live, same.memorySnapshot().live_requested_bytes);
    try std.testing.expectEqual(h.Spans.collect(&source).bytes() + h.Spans.collect(&same).bytes() + h.shared.control_bytes, tracker.live);
    same.deinit();
    try std.testing.expectEqual(source_live, tracker.live);
    try std.testing.expectEqual(source_live, p.live_requested_bytes);

    var other_tracker: h.Tracker = .{};
    var q: C.EncodeMemoryProfile = .{};
    var other = try h.shared.Lease.init(other_tracker.allocator(), cap, &q, 0);
    var other_alive = true;
    defer if (other_alive) other.deinit();
    const source_before = p;
    var distinct = try source.clone(other.allocator());
    try std.testing.expectEqual(cap, distinct.memorySnapshot().limit.?);
    try std.testing.expectEqualDeep(source_before, p);
    try std.testing.expectEqual(other_tracker.live, q.live_requested_bytes);
    distinct.deinit();
    try std.testing.expectEqual(h.shared.control_bytes, other_tracker.live);
    try other.setLimit(cap + 4096);
    if (source.clone(other.allocator())) |value| {
        var unexpected = value;
        unexpected.deinit();
        return error.TestUnexpectedResult;
    } else |err| try std.testing.expect(err == error.InvalidBlockPlan);
    var overridden = try source.cloneWithMemoryPolicy(other.allocator(), null, null);
    try std.testing.expectEqual(cap + 4096, overridden.memorySnapshot().limit.?);
    overridden.deinit();
    var wrong_profile: C.EncodeMemoryProfile = .{};
    const target_before = q;
    if (source.cloneWithMemoryPolicy(other.allocator(), cap + 4096, &wrong_profile)) |value| {
        var unexpected = value;
        unexpected.deinit();
        return error.TestUnexpectedResult;
    } else |err| try std.testing.expect(err == error.InvalidBlockPlan);
    try std.testing.expectEqualDeep(target_before, q);
    try std.testing.expect(!wrong_profile.available);
    try std.testing.expectEqualDeep(source_before, p);
    other.deinit();
    other_alive = false;
    try other_tracker.balanced();
    source.deinit();
    source_alive = false;
    try std.testing.expectEqual(h.shared.control_bytes, tracker.live);
    parent.deinit();
    parent_alive = false;
    try tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), p.live_requested_bytes);
}

fn explicitlySharedOwnedState(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    var tracker: h.Tracker = .{};
    var p: C.EncodeMemoryProfile = .{};
    var prefix: std.ArrayList(u8) = .empty;
    defer prefix.deinit(h.a);
    var source = try warm(C, E, kind, &tracker, &p, &prefix);
    var source_alive = true;
    defer if (source_alive) source.deinit();
    const raw = h.rawOf(&source);
    const inherited = raw.resources.allocator(raw.allocator);
    try std.testing.expect(h.shared.isTracked(inherited));
    var clone = try source.clone(inherited);
    var clone_alive = true;
    defer if (clone_alive) clone.deinit();
    try std.testing.expectEqual(tracker.live, p.live_requested_bytes);
    try std.testing.expectEqual(tracker.live, source.memorySnapshot().live_requested_bytes);
    try std.testing.expectEqual(tracker.live, clone.memorySnapshot().live_requested_bytes);
    try std.testing.expectEqual(h.Spans.collect(&source).bytes() + h.Spans.collect(&clone).bytes() + h.shared.control_bytes, tracker.live);
    source.deinit();
    source_alive = false;
    try std.testing.expectEqual(h.Spans.collect(&clone).bytes() + h.shared.control_bytes, tracker.live);
    try std.testing.expectEqual(tracker.live, p.live_requested_bytes);
    // The backing/profile outlive both leases; the shared clone remains usable
    // after the source owner is destroyed.
    var tail: std.ArrayList(u8) = .empty;
    defer tail.deinit(h.a);
    try tail.appendSlice(h.a, prefix.items);
    try h.drain(&clone, &tail, 31, false, &tracker, &p);
    try h.feed(&clone, h.suffix, &tail, 11, 31, &tracker, &p);
    try h.finish(&clone, &tail, 31, &tracker, &p);
    const plain = try std.mem.concat(h.a, u8, &.{ h.payload[0..211], h.suffix });
    defer h.a.free(plain);
    try h.decoded(C, kind, tail.items, plain, if (kind == .gzip) "" else h.dictionary);
    clone.deinit();
    clone_alive = false;
    try tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), p.live_requested_bytes);
}

pub fn run(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    try singletonDefinedness(C, E, kind, std.heap.page_allocator);
    if (comptime !@import("builtin").single_threaded) try singletonDefinedness(C, E, kind, std.heap.smp_allocator);
    try independent(C, E, kind);
    try trackedParents(C, E, kind);
    try explicitlySharedOwnedState(C, E, kind);
    std.debug.print("deflate_stream_budget stage=clone-authority type={s} ordinary_independent=true explicit_parent_aggregate=true\n", .{@typeName(E)});
}
