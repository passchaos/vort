const std = @import("std");
const br = @import("../../br.zig");
const t = std.testing;
const a = t.allocator;
const Copy = br.IncrementalCopyStreamDecoder;
const Owned = br.IncrementalStreamDecoder;

// libbrotli 1.2.0, quality 6, WBITS=10. See the format note for the generator.
const upstream_wire = @embedFile("testdata/borrowed-output.br");
const upstream_len = 154856;
const upstream_sha256 = "223a2a08f2ce52e8e37a5eb51576cc3be508a162c6fb200cfd7b6bfd66b23ff5";

// Stored "abcd", then a final compressed block copying four bytes at
// distance four. This also exercises distance == ring length.
const cross_wire = [_]u8{ 0x30, 0, 0x10, 'a', 'b', 'c', 'd', 0x31, 0, 0, 8, 2, 0x2f, 4, 0x89, 9 };
const cross_end = 7;

fn takeAll(decoder: anytype, wire: []const u8, output: []u8, chunk: usize, limit: usize) !bool {
    var read: usize = 0;
    var written: usize = 0;
    var shortened = false;
    while (true) {
        const input = wire[read..][0..@min(chunk, wire.len - read)];
        const step = try decoder.stepBorrowed(input, limit);
        try t.expectEqual(step.progress.output_written, step.output.len);
        try t.expect(step.progress.input_read <= input.len);
        try t.expect(step.output.len <= limit);
        try t.expect(step.output.len <= output.len - written);
        if (step.output.len != 0) {
            const ring = if (@TypeOf(decoder.*) == Owned) decoder.history.items else decoder.history;
            try t.expectEqual(@intFromPtr(ring.ptr) + written % ring.len, @intFromPtr(step.output.ptr));
            shortened = shortened or (step.output.len < limit and (written + step.output.len) % ring.len == 0);
        }
        @memcpy(output[written..][0..step.output.len], step.output);
        read += step.progress.input_read;
        written += step.output.len;
        if (step.status == .done) break;
        try t.expect(step.progress.input_read != 0 or step.output.len != 0);
    }
    try decoder.finish();
    try t.expectEqual(wire.len, read);
    try t.expectEqual(output.len, written);
    return shortened;
}

fn expectUpstream(output: []const u8) !void {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var expected: [Sha256.digest_length]u8 = undefined;
    _ = try std.fmt.hexToBytes(&expected, upstream_sha256);
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(output, &digest, .{});
    try t.expectEqualSlices(u8, &expected, &digest);
}

test "Brotli stream contracts borrowed output wraps the reference history ring" {
    const output = try a.alloc(u8, upstream_len);
    defer a.free(output);
    var ring: [1008]u8 = undefined;
    var copy = Copy.initWithOptions(&ring, .{ .expected_output_len = upstream_len });
    try t.expect(try takeAll(&copy, upstream_wire, output, 17, 173));
    try expectUpstream(output);

    var owned = Owned.initWithOptions(a, .{ .max_working_memory = ring.len });
    defer owned.deinit();
    try t.expect(try takeAll(&owned, upstream_wire, output, upstream_wire.len, 173));
    try expectUpstream(output);
    try t.expectEqual(ring.len, owned.peakWorkingMemoryBytes());

    try owned.resetWithOptions(.{
        .max_working_memory = ring.len,
        .expected_output_len = upstream_len,
        .expected_compressed_len = upstream_wire.len,
    });
    try t.expect(try takeAll(&owned, upstream_wire, output, 1, 199));
    try expectUpstream(output);
}

test "Brotli stream contracts borrowed output survives same-ring copies and mixes with caller output" {
    inline for (.{ Copy, Owned }) |Decoder| {
        var ring: [4]u8 = undefined;
        var decoder = if (Decoder == Copy) Copy.init(&ring) else Owned.initWithOptions(a, .{
            .max_history_len = 4,
            .max_working_memory = 4,
        });
        defer if (Decoder == Owned) decoder.deinit();
        const poll = try decoder.stepBorrowed(&cross_wire, 0);
        try t.expectEqual(.need_output, poll.status);
        try t.expectEqual(@as(usize, 0), poll.output.len);

        const first = try decoder.stepBorrowed(cross_wire[poll.progress.input_read..], 4);
        try t.expectEqualStrings("abcd", first.output);
        var read = poll.progress.input_read + first.progress.input_read;
        try t.expectEqual(@as(usize, cross_end), read);
        const second = try decoder.stepBorrowed(cross_wire[read..], 4);
        try t.expectEqualStrings("abcd", second.output);
        try t.expectEqual(@intFromPtr(first.output.ptr), @intFromPtr(second.output.ptr));
        read += second.progress.input_read;
        const done = try decoder.stepBorrowed(cross_wire[read..], 4);
        try t.expectEqual(.done, done.status);
        try t.expectEqual(@as(usize, 0), done.output.len);
        try decoder.finish();

        var next: Decoder.Options = .{ .max_output_len = 8 };
        if (Decoder == Owned) next.max_history_len = ring.len;
        try decoder.nextFrame(next);
        var copied: [2]u8 = undefined;
        const copy = try decoder.step(&cross_wire, &copied);
        try t.expectEqualStrings("ab", &copied);
        const borrowed = try decoder.stepBorrowed(cross_wire[copy.progress.input_read..], 1);
        try t.expectEqualStrings("c", borrowed.output);
        read = copy.progress.input_read + borrowed.progress.input_read;
        const rest = try decoder.stepBorrowed(cross_wire[read..], 9);
        try t.expectEqualStrings("d", rest.output);
        read += rest.progress.input_read;
        var tail: [4]u8 = undefined;
        try t.expectEqual(.done, (try decoder.step(cross_wire[read..], &tail)).status);
        try t.expectEqualStrings("abcd", &tail);
        try t.expectEqual(@as(br.Counter, 2), decoder.snapshot().frame_count);
        try t.expectEqual(@as(br.Counter, 16), decoder.snapshot().total_output);
    }
}

test "Brotli stream contracts borrowed output stops before owned growth and preserves resource errors" {
    var owned = Owned.initWithOptions(a, .{ .max_working_memory = 12 });
    defer owned.deinit();
    const first = try owned.stepBorrowed(&cross_wire, 16);
    try t.expectEqualStrings("abcd", first.output);
    try t.expectEqual(@as(usize, cross_end), first.progress.input_read);
    try t.expectEqual(@as(usize, 4), owned.workingMemoryBytes());
    const second = try owned.stepBorrowed(cross_wire[cross_end..], 16);
    try t.expectEqualStrings("abcd", second.output);
    try t.expectEqual(.done, second.status);
    try t.expectEqual(@as(usize, 8), owned.workingMemoryBytes());

    try owned.resetWithOptions(.{ .max_working_memory = 4 });
    try t.expectEqualStrings("abcd", (try owned.stepBorrowed(&cross_wire, 16)).output);
    try t.expectError(error.WorkingMemoryLimitExceeded, owned.stepBorrowed(cross_wire[cross_end..], 16));
    const failure = owned.snapshot();
    try t.expectEqual(@as(br.Counter, 4), failure.total_output);
    try t.expectEqual(@as(usize, 0), failure.last_step_progress.output_written);
    try t.expectError(error.WorkingMemoryLimitExceeded, owned.stepBorrowed("", 16));

    var captured: [8]u8 = undefined;
    try owned.resetWithOptions(.{ .max_history_len = 0, .max_working_memory = 0, .metadata_output = &captured });
    const empty = try br.encodeStoredStreamWithOptionsAlloc(a, "", .{ .metadata = "observed" });
    defer a.free(empty);
    var no_output: [0]u8 = .{};
    _ = try takeAll(&owned, empty, &no_output, 1, 2);
    try t.expectEqualStrings("observed", &captured);
    try t.expectEqual(@as(usize, 0), owned.peakWorkingMemoryBytes());
}

test "Brotli stream contracts borrowed output preserves compound and static dictionary bytes" {
    const raw_wire = [_]u8{ 0x1b, 0x3e, 0x00, 0x00, 0x24, 0x00, 0xe2, 0x98, 0xc0, 0x52, 0x00 };
    const raw_plain = "private-context-token: q9Vg6Pj8aQk4T0zY3xWB1hD2yZU7NCMvR5sFEaL0";
    const static_wire = [_]u8{ 66, 1, 0, 60, 4, 64, 0, 19, 149 };
    inline for (.{ Copy, Owned }) |Decoder| {
        var ring: [16]u8 = undefined;
        var decoder = if (Decoder == Copy) Copy.init(&ring) else Owned.init(a);
        defer if (Decoder == Owned) decoder.deinit();
        try decoder.attachRawDictionary(raw_plain[0..23]);
        try decoder.attachRawDictionary(raw_plain[23..]);
        var raw: [raw_plain.len]u8 = undefined;
        _ = try takeAll(&decoder, &raw_wire, &raw, 1, 3);
        try t.expectEqualStrings(raw_plain, &raw);
        decoder.reset();
        var text: [11]u8 = undefined;
        _ = try takeAll(&decoder, &static_wire, &text, 1, 2);
        try t.expectEqualStrings("information", &text);
    }
}

test "Brotli stream contracts borrowed output rejects writable aliases before progress" {
    var ring: [16]u8 = @splat(0);
    @memcpy(&ring, &cross_wire);
    var copy = Copy.init(&ring);
    const before = copy.snapshot();
    try t.expectError(error.InvalidBlockPlan, copy.stepBorrowed(&ring, 16));
    try t.expectEqualDeep(before, copy.snapshot());
    try t.expectEqualSlices(u8, &cross_wire, &ring);

    const prefixes = [_][]const u8{ring[12..]};
    copy.resetWithOptions(.{ .decode = .{ .shared_dictionary = .{ .raw_prefixes = &prefixes } } });
    const bound = copy.snapshot();
    try t.expectError(error.InvalidBlockPlan, copy.stepBorrowed(&cross_wire, 16));
    try t.expectEqualDeep(bound, copy.snapshot());

    var owned = Owned.init(a);
    defer owned.deinit();
    const first = try owned.stepBorrowed(&cross_wire, 16);
    const state = owned.snapshot();
    try t.expectError(error.InvalidBlockPlan, owned.stepBorrowed(first.output, 16));
    try t.expectEqualDeep(state, owned.snapshot());
    try t.expectEqualStrings("abcd", first.output);
    try t.expectEqualStrings("abcd", (try owned.stepBorrowed(cross_wire[cross_end..], 16)).output);
}

test "Brotli stream contracts borrowed output retains trailing and failed-call accounting" {
    const static_wire = [_]u8{ 66, 1, 0, 60, 4, 64, 0, 19, 149 };
    const joined = static_wire ++ "outer";
    inline for (.{ Copy, Owned }) |Decoder| {
        var ring: [16]u8 = undefined;
        var decoder = if (Decoder == Copy) Copy.initWithOptions(&ring, .{ .allow_trailing_data = true }) else Owned.initWithOptions(a, .{ .allow_trailing_data = true });
        defer if (Decoder == Owned) decoder.deinit();
        const prefix = try decoder.stepBorrowed(joined, 16);
        try t.expectEqual(.done, prefix.status);
        try t.expectEqualStrings("information", prefix.output);
        const buffered_tail = decoder.trailingInput();
        try t.expectEqualStrings("outer"[0..buffered_tail.len], buffered_tail);
        try t.expectEqualStrings("outer"[buffered_tail.len..], joined[prefix.progress.input_read..]);

        if (Decoder == Copy) decoder.resetWithOptions(.{}) else try decoder.resetWithOptions(.{});
        try t.expectError(error.TrailingData, decoder.stepBorrowed(joined, 16));
        const state = decoder.snapshot();
        try t.expectEqual(@as(usize, 11), state.last_step_progress.output_written);
        try t.expectEqual(@as(br.Counter, 11), state.total_output);
        try t.expectEqual(@as(?br.Counter, 11), state.error_output_offset);
        try t.expectError(error.TrailingData, decoder.finish());
    }
}
