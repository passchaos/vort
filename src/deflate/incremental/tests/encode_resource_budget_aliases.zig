//! Profile storage is a mutable writer, including before its first record.
const std = @import("std");
const h = @import("encode_resource_budget_helpers.zig");
const Profile = h.shared.EncodeMemoryProfile;

fn reject(encoder: anytype, input: []const u8, output: []u8, profile: *Profile) !void {
    h.setPolicy(encoder, null, profile);
    var saved = try h.Saved.init(encoder);
    defer saved.deinit();
    const profile_before = try h.a.dupe(u8, std.mem.asBytes(profile));
    defer h.a.free(profile_before);
    const input_before = try h.a.dupe(u8, input);
    defer h.a.free(input_before);
    const output_before = try h.a.dupe(u8, output);
    defer h.a.free(output_before);
    switch (encoder.stepDetailed(input, output)) {
        .result => return error.TestUnexpectedResult,
        .failure => |failed| {
            try std.testing.expect(failed.err == error.InvalidBlockPlan);
            try std.testing.expectEqualDeep(h.core.Progress{}, failed.progress);
        },
    }
    try std.testing.expectEqualSlices(u8, profile_before, std.mem.asBytes(profile));
    try std.testing.expectEqualSlices(u8, input_before, input);
    try std.testing.expectEqualSlices(u8, output_before, output);
    try saved.unchanged(encoder);
}

fn profileAt(bytes: []u8) ?*Profile {
    const start = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), @alignOf(Profile));
    const offset = start - @intFromPtr(bytes.ptr);
    if (offset > bytes.len or bytes.len - offset < @sizeOf(Profile)) return null;
    return @ptrFromInt(start);
}

pub fn run(comptime C: type, comptime E: type, comptime kind: h.Kind) !void {
    var tracker: h.Tracker = .{};
    var monitor: C.EncodeMemoryProfile = .{};
    var encoder = try h.init(C, E, kind, tracker.allocator(), null, &monitor);
    var alive = true;
    defer if (alive) encoder.deinit();
    try h.seedAll(&encoder);
    _ = try h.step(&encoder, "", &.{}, &tracker, &monitor);
    var output: [64]u8 align(@alignOf(Profile)) = @splat(0x6c);
    const receiver_profile: *Profile = @ptrCast(@alignCast(&encoder));
    try reject(&encoder, "", &output, receiver_profile);
    h.setPolicy(&encoder, null, &monitor);

    var input: [128]u8 align(@alignOf(Profile)) = @splat(0x73);
    const input_profile: *Profile = @ptrCast(&input);
    input_profile.* = .{ .available = true, .peak_requested_bytes = 37, .live_requested_bytes = 19 };
    try reject(&encoder, &input, &output, input_profile);
    h.setPolicy(&encoder, null, &monitor);
    const output_profile: *Profile = @ptrCast(&output);
    output_profile.* = .{ .available = true, .peak_requested_bytes = 47, .live_requested_bytes = 23 };
    try reject(&encoder, "", &output, output_profile);
    h.setPolicy(&encoder, null, &monitor);

    var borrowed: [128]u8 align(@alignOf(Profile)) = @splat(0x64);
    const borrowed_profile: *Profile = @ptrCast(&borrowed);
    borrowed_profile.* = .{ .available = true, .peak_requested_bytes = 53, .live_requested_bytes = 29 };
    const raw = h.rawOf(&encoder);
    const previous_dictionary = raw.dictionary;
    raw.dictionary = &borrowed;
    if (@hasField(E, "dictionary")) encoder.dictionary = &borrowed;
    try reject(&encoder, "", &output, borrowed_profile);
    raw.dictionary = previous_dictionary;
    if (@hasField(E, "dictionary")) encoder.dictionary = previous_dictionary;
    h.setPolicy(&encoder, null, &monitor);
    if (kind == .gzip) {
        const previous_extra = encoder.options.header.extra;
        encoder.options.header.extra = &borrowed;
        try reject(&encoder, "", &output, borrowed_profile);
        encoder.options.header.extra = previous_extra;
        h.setPolicy(&encoder, null, &monitor);
    }

    // Empty logical lists still own the complete allocation, including tails.
    // No initialized Profile is written into a receiver or owned span here.
    const spans = h.Spans.collect(&encoder);
    try std.testing.expectEqual(@as(usize, if (kind == .raw) 8 else 9), spans.len);
    var checked: usize = 0;
    for (spans.values[0..spans.len]) |span| {
        const target = profileAt(span[span.len - @min(span.len, @sizeOf(Profile) + @alignOf(Profile)) ..]) orelse return error.TestUnexpectedResult;
        try reject(&encoder, "", &output, target);
        h.setPolicy(&encoder, null, &monitor);
        checked += 1;
    }
    try std.testing.expectEqual(spans.len, checked);
    const effective = raw.resources.allocator(raw.allocator);
    try std.testing.expect(h.shared.isTracked(effective));
    const control_profile: *Profile = @ptrCast(@alignCast(effective.ptr));
    try reject(&encoder, "", &output, control_profile);
    h.setPolicy(&encoder, null, &monitor);
    encoder.deinit();
    alive = false;
    try tracker.balanced();
    try std.testing.expectEqual(@as(usize, 0), monitor.live_requested_bytes);
    std.debug.print("deflate_stream_budget stage=profile-aliases type={s} owned_spans={d} profile_writes_on_rejection=0\n", .{ @typeName(E), checked });
}
