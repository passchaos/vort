const std = @import("std");
const wire = @import("wire.zig");
const t = std.testing;

pub fn failures(comptime Api: type) !void {
    const Case = struct {
        fn run(allocator: std.mem.Allocator, input: []const u8, budget: usize) !void {
            var work: Api.Workspace = .{};
            defer work.deinit(allocator);
            work.state.previous_huffman_plan = (try Api.prepare(input, null)).nextHuffman();
            const before = work;
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            try out.appendSlice(allocator, "prefix");
            var profile: Api.Profile = .{};
            const emitted = profile.emitted();
            work.write(allocator, &out, input, true, .{ .strategy = .greedy, .selection = .fast_compressed, .match_search_budget = budget, .control_profile = &profile }, null, "", 0, false) catch |err| {
                try t.expectEqualSlices(u8, "prefix", out.items);
                try Api.Workspace.expectState(&before, &work);
                try t.expectEqualDeep(emitted, profile.emitted());
                return err;
            };
        }
    };
    const huffman = try wire.payload(t.allocator, 1024, 8, 192, 0x325701da);
    defer t.allocator.free(huffman);
    try t.checkAllAllocationFailures(t.allocator, Case.run, .{ huffman, @as(usize, 0) });
    try t.checkAllAllocationFailures(t.allocator, Case.run, .{ "abcd" ** 256, @as(usize, 24) });

    const plan = try Api.prepare(huffman, null);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try out.appendSlice(t.allocator, "prefix");
    var forbidden = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, Api.append(forbidden.allocator(), &out, huffman, true, &plan));
    try t.expectEqualSlices(u8, "prefix", out.items);
    try Api.append(t.allocator, &out, huffman, true, &plan);
    try t.expectEqual(@as(usize, 6) + plan.wireBytes(), out.items.len);
}

pub fn quota(comptime Api: type) !void {
    const input = try wire.payload(t.allocator, 1024, 8, 0, 0x212f2abc);
    defer t.allocator.free(input);
    var measured: Api.MemoryProfile = .{};
    const options: Api.Options = .{ .strategy = .greedy, .selection = .fast_compressed, .match_search_budget = 0, .memory_profile = &measured };
    const initial = try Api.publicFrame(t.allocator, input, options);
    defer t.allocator.free(initial.frame);
    const peak = measured.peak_requested_bytes;
    try t.expect(peak != 0);
    var exact = options;
    exact.memory_profile = null;
    exact.max_total_working_memory = peak;
    const at_peak = try Api.publicFrame(t.allocator, input, exact);
    defer t.allocator.free(at_peak.frame);
    try t.expectEqualSlices(u8, initial.frame, at_peak.frame);
    var below = exact;
    below.max_total_working_memory = peak - 1;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try out.appendSlice(t.allocator, "prefix");
    var profile: Api.Profile = .{};
    below.control_profile = &profile;
    const before = profile.emitted();
    try t.expectError(error.WorkingMemoryLimitExceeded, Api.publicAppend(t.allocator, &out, input, below));
    try t.expectEqualSlices(u8, "prefix", out.items);
    try t.expectEqualDeep(before, profile.emitted());
    var backing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, Api.publicFrame(backing.allocator(), input, exact));
    const recovered = try Api.publicFrame(t.allocator, input, exact);
    defer t.allocator.free(recovered.frame);
    try t.expectEqualSlices(u8, initial.frame, recovered.frame);
    std.debug.print("ZSTD_FALLBACK_REQUESTED_PEAK={d}\n", .{peak});
}
