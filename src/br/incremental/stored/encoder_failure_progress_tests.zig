const std = @import("std");
const core = @import("../../../core.zig");
const br = @import("../../../br.zig");

const allocator = std.testing.allocator;
const testing = std.testing;
const Encoder = br.IncrementalStoredStreamEncoder;
const plaintext = "immutable plaintext, accepted in stored blocks." ** 12;
const metadata = "\x00metadata\xff";
const canary = 0xa5;

const Run = struct {
    wire: []u8,
    allocations: usize,
    failures: usize,
    failure_with_input: bool,
    failure_with_output: bool,
};

const Driver = struct {
    const Input = enum { plaintext, metadata };
    const Receipt = struct { progress: core.Progress, status: ?core.StepResult.Status };

    encoder: *Encoder,
    heap: *testing.FailingAllocator,
    wire: std.ArrayList(u8) = .empty,
    plain_read: usize = 0,
    failures: usize = 0,
    failure_with_input: bool = false,
    failure_with_output: bool = false,

    fn step(self: *Driver, mode: Input, input: []const u8) !Receipt {
        var output: [512]u8 = @splat(canary);
        const outcome = switch (mode) {
            .plaintext => self.encoder.stepDetailed(input, &output),
            .metadata => self.encoder.stepMetadataDetailed(input, &output),
        };
        const receipt: Receipt = switch (outcome) {
            .result => |result| .{ .progress = result.progress, .status = result.status },
            .failure => |failure| failure: {
                try testing.expectEqual(error.OutOfMemory, failure.err);
                try testing.expect(self.heap.has_induced_failure);
                self.failures += 1;
                self.failure_with_input = self.failure_with_input or failure.progress.input_read != 0;
                self.failure_with_output = self.failure_with_output or failure.progress.output_written != 0;
                self.heap.fail_index = std.math.maxInt(usize);
                break :failure .{ .progress = failure.progress, .status = null };
            },
        };
        const progress = receipt.progress;
        try testing.expect(progress.input_read <= input.len);
        try testing.expect(progress.output_written <= output.len);
        for (output[progress.output_written..]) |byte| try testing.expectEqual(@as(u8, canary), byte);
        if (mode == .plaintext) self.plain_read += progress.input_read;
        try self.wire.appendSlice(allocator, output[0..progress.output_written]);
        const snapshot = self.encoder.snapshot();
        try testing.expectEqual(self.plain_read, snapshot.input_read);
        try testing.expectEqual(self.wire.items.len, snapshot.output_written);
        return receipt;
    }

    fn feed(self: *Driver, mode: Input, input: []const u8) !void {
        var cursor: usize = 0;
        while (cursor < input.len) {
            const receipt = try self.step(mode, input[cursor..]);
            cursor += receipt.progress.input_read;
            if (receipt.status) |status| {
                try testing.expect(status != .done);
                try testing.expect(receipt.progress.input_read != 0 or receipt.progress.output_written != 0);
            }
        }
    }

    fn drain(self: *Driver, until: core.StepResult.Status) !void {
        while (true) {
            const receipt = try self.step(.plaintext, "");
            const status = receipt.status orelse continue;
            if (status == until) return;
            try testing.expectEqual(.need_output, status);
            try testing.expect(receipt.progress.output_written != 0);
        }
    }
};

fn encode(fail_index: usize) !Run {
    // Growing either buffer must use a physical replacement allocation.
    var heap = testing.FailingAllocator.init(allocator, .{ .fail_index = fail_index, .resize_fail_index = 0 });
    var encoder = Encoder.initWithOptions(heap.allocator(), .{
        .block_len = 211,
        .stream = .{ .metadata = "prefix metadata with a complete output byte" },
    });
    defer encoder.deinit();
    var driver: Driver = .{ .encoder = &encoder, .heap = &heap };
    errdefer driver.wire.deinit(allocator);

    const split = 257;
    try driver.feed(.plaintext, plaintext[0..split]);
    try encoder.beginMetadata(metadata.len);
    try driver.feed(.metadata, metadata);
    try testing.expect(!encoder.snapshot().metadata_pending);
    try driver.feed(.plaintext, plaintext[split..]);
    encoder.flush();
    try driver.drain(.need_input);
    try encoder.finish();
    try driver.drain(.done);
    try testing.expectEqual(plaintext.len, driver.plain_read);
    return .{
        .wire = try driver.wire.toOwnedSlice(allocator),
        .allocations = heap.allocations,
        .failures = driver.failures,
        .failure_with_input = driver.failure_with_input,
        .failure_with_output = driver.failure_with_output,
    };
}

test "Brotli encoder failure progress preserves delivered wire and accepted input" {
    const baseline = try encode(std.math.maxInt(usize));
    defer allocator.free(baseline.wire);
    const decoded = try br.decodeStreamAlloc(allocator, baseline.wire);
    defer allocator.free(decoded);
    try testing.expectEqualSlices(u8, plaintext, decoded);
    try testing.expect(baseline.allocations != 0);
    var saw_input = false;
    var saw_output = false;
    for (0..baseline.allocations) |ordinal| {
        const retried = try encode(ordinal);
        defer allocator.free(retried.wire);
        try testing.expectEqual(@as(usize, 1), retried.failures);
        try testing.expectEqualSlices(u8, baseline.wire, retried.wire);
        saw_input = saw_input or retried.failure_with_input;
        saw_output = saw_output or retried.failure_with_output;
    }
    try testing.expect(saw_input and saw_output);
}

test "Brotli encoder failure progress is empty when metadata or quota admission refuses" {
    var encoder = Encoder.initWithOptions(allocator, .{ .stream = .{ .max_total_working_memory = 0 } });
    defer encoder.deinit();
    var output: [32]u8 = @splat(canary);
    const before = encoder.snapshot();
    const plain = encoder.stepDetailed(plaintext, &output);
    try testing.expectEqual(error.WorkingMemoryLimitExceeded, plain.failure.err);
    try testing.expectEqual(core.Progress{}, plain.failure.progress);
    try testing.expectEqual(before, encoder.snapshot());

    try encoder.beginMetadata(metadata.len);
    const meta_before = encoder.snapshot();
    const meta = encoder.stepMetadataDetailed(metadata ++ "x", &output);
    try testing.expectEqual(error.SizeMismatch, meta.failure.err);
    try testing.expectEqual(core.Progress{}, meta.failure.progress);
    try testing.expectEqual(meta_before, encoder.snapshot());
    for (output) |byte| try testing.expectEqual(@as(u8, canary), byte);
}
