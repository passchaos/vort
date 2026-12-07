//! Public scoped calls retain complete admission, unlike private wrapper bridges.
const std = @import("std");
const core = @import("../../../core.zig");
const saved = @import("encode_borrows/helpers.zig");
const a = std.testing.allocator;

pub fn run(comptime C: type) !void {
    inline for (.{ C.RawDeflateIncrementalFixedEncoder, C.RawDeflateIncrementalBestEncoder }) |E| {
        try receiverAliases(E);
        try spareAliases(E);
        try missingScope(C, E);
        try pendingOverflow(C, E);
        try afterSuccess(C, E);
    }
}

fn configured(comptime E: type) E.Options {
    return .{ .block_len = 16, .compression = .{ .parser = .hash } };
}

fn reject(encoder: anytype, input: []const u8, output: []u8, expected: anyerror) !void {
    var state = try saved.Saved.init(encoder);
    defer state.deinit();
    const input_before = try a.dupe(u8, input);
    defer a.free(input_before);
    const output_before = try a.dupe(u8, output);
    defer a.free(output_before);
    const budget_before = encoder.memorySnapshot();
    switch (encoder.stepScopedDetailed(input, output)) {
        .result => return error.TestUnexpectedResult,
        .failure => |failure| {
            try std.testing.expectEqual(expected, failure.err);
            try std.testing.expectEqualDeep(core.Progress{}, failure.progress);
        },
    }
    try state.expectUnchanged(encoder);
    try std.testing.expectEqualDeep(budget_before, encoder.memorySnapshot());
    try std.testing.expectEqualSlices(u8, input_before, input);
    try std.testing.expectEqualSlices(u8, output_before, output);
}

fn receiverAliases(comptime E: type) !void {
    var encoder = E.initWithOptions(a, configured(E));
    defer encoder.deinit();
    var caller: [64]u8 = @splat(0xa5);
    const receiver = std.mem.asBytes(&encoder);
    try reject(&encoder, "", receiver[0..1], error.InvalidBlockPlan);
    try reject(&encoder, "", receiver[receiver.len - 1 ..], error.InvalidBlockPlan);
    try reject(&encoder, receiver[0..1], &caller, error.InvalidBlockPlan);
    for (caller) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}

fn spareAliases(comptime E: type) !void {
    var encoder = E.initWithOptions(a, configured(E));
    defer encoder.deinit();
    // A successful public managed call populates real owned storage. Reset
    // retains its capacities, then reserve actual spare storage in all lists.
    const prime = try encoder.stepDetailed(saved.prefix, &.{}).unwrap();
    try std.testing.expect(prime.progress.input_read != 0);
    encoder.reset();
    try saved.reserveAll(&encoder);
    const spans = saved.Owned.collect(&encoder);
    try std.testing.expectEqual(@as(usize, 8), spans.len);
    var caller: [64]u8 = @splat(0xa5);
    for (spans.entries[0..spans.len]) |span| {
        try std.testing.expect(span.len != 0);
        const spare = span[span.len - 1 ..];
        try reject(&encoder, "", spare, error.InvalidBlockPlan);
        try reject(&encoder, spare, &caller, error.InvalidBlockPlan);
    }
    for (caller) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}

fn missingScope(comptime C: type, comptime E: type) !void {
    var profile: C.EncodeMemoryProfile = .{ .available = true, .peak_requested_bytes = 47, .live_requested_bytes = 19, .limit = 97 };
    const original = profile;
    var capped = configured(E);
    capped.compression.max_total_working_memory = 4096;
    var observed = configured(E);
    observed.compression.memory_profile = &profile;
    for ([_]E.Options{ capped, observed }) |options| {
        var encoder = E.initWithOptions(a, options);
        defer encoder.deinit();
        try std.testing.expect(!encoder.memorySnapshot().available);
        var caller: [64]u8 = @splat(0xa5);
        // Scoped entry borrows a previously admitted policy; it must not
        // silently create a lease or write a requested observer on mismatch.
        try reject(&encoder, "abc", &caller, error.InvalidBlockPlan);
        try std.testing.expectEqualDeep(original, profile);
        for (caller) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
}

fn feedScoped(encoder: anytype, input: []const u8, wire: *std.ArrayList(u8)) !void {
    var consumed: usize = 0;
    var output: [17]u8 = undefined;
    for (0..128) |_| {
        if (consumed == input.len) return;
        const result = try encoder.stepScopedDetailed(input[consumed..], &output).unwrap();
        consumed += result.progress.input_read;
        try wire.appendSlice(a, output[0..result.progress.output_written]);
        try std.testing.expect(result.progress.input_read != 0 or result.progress.output_written != 0);
    }
    return error.TestUnexpectedResult;
}

fn finishScoped(comptime C: type, encoder: anytype, wire: *std.ArrayList(u8), input: []const u8) !void {
    encoder.finish();
    var output: [17]u8 = undefined;
    var done = false;
    for (0..128) |_| {
        const result = try encoder.stepScopedDetailed("", &output).unwrap();
        try wire.appendSlice(a, output[0..result.progress.output_written]);
        if (result.status == .done) {
            done = true;
            break;
        }
        try std.testing.expect(result.status == .need_output);
    }
    try std.testing.expect(done);
    const decoded = try C.decodeRawAutoAlloc(a, wire.items);
    defer a.free(decoded);
    try std.testing.expectEqualSlices(u8, input, decoded);
    try std.testing.expectEqual(core.stream_count.fromLocal(input.len), encoder.snapshot().input_read);
    try std.testing.expectEqual(core.stream_count.fromLocal(wire.items.len), encoder.snapshot().output_written);
}

fn pendingOverflow(comptime C: type, comptime E: type) !void {
    var encoder = E.initWithOptions(a, configured(E));
    defer encoder.deinit();
    const prime = try encoder.stepDetailed(saved.prefix, &.{}).unwrap();
    try std.testing.expect(prime.progress.input_read > 0 and prime.progress.output_written == 0);
    try std.testing.expect(encoder.snapshot().pending_output > 0);
    const total = encoder.total_output;
    // Reach the counter boundary with a real pending block, without creating
    // a synthetic pending slice or pretending a publication already occurred.
    encoder.total_output = std.math.maxInt(core.StreamCount);
    var caller: [64]u8 = @splat(0xa5);
    try reject(&encoder, "", &caller, error.IntegerOverflow);
    for (caller) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    encoder.total_output = total;
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(a);
    try feedScoped(&encoder, saved.prefix[prime.progress.input_read..], &wire);
    try finishScoped(C, &encoder, &wire, saved.prefix);
}

fn afterSuccess(comptime C: type, comptime E: type) !void {
    var encoder = E.initWithOptions(a, configured(E));
    defer encoder.deinit();
    var caller: [64]u8 = @splat(0xa5);
    const accepted = try encoder.stepDetailed("abc", &caller).unwrap();
    try std.testing.expectEqual(@as(usize, 3), accepted.progress.input_read);
    const receiver = std.mem.asBytes(&encoder);
    try reject(&encoder, "", receiver[0..1], error.InvalidBlockPlan);
    try reject(&encoder, receiver[receiver.len - 1 ..], &caller, error.InvalidBlockPlan);
    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(a);
    try wire.appendSlice(a, caller[0..accepted.progress.output_written]);
    try finishScoped(C, &encoder, &wire, "abc");
}
