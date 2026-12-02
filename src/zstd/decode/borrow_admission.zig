//! Admit direct output only when it preserves every input and dictionary borrow.
const std = @import("std");
const core = @import("../../core.zig");
const stable = @import("stable_output.zig");

pub fn validateInputOutput(frame: []const u8, output: []const u8) core.Error!void {
    try stable.validateAlias(output, frame);
}

/// Check the complete configured storage, including entropy bytes preceding
/// content and the full prepared object rather than just its active tables.
pub fn validateDictionary(output: []const u8, dictionary: anytype) core.Error!void {
    try stable.validateAlias(output, dictionary.content);
    if (dictionary.standard_bytes) |bytes| try stable.validateAlias(output, bytes);
    if (dictionary.prepared) |prepared| try stable.validateAlias(output, std.mem.asBytes(prepared));
}

/// All catalog entries remain live borrows, even when an earlier frame selects
/// only one dictionary. Protect the descriptor slab before reading entries.
pub fn validateOptions(output: []const u8, options: anytype) core.Error!void {
    if (options.dictionary) |dictionary| try validateDictionary(output, dictionary);
    if (options.dictionary_set) |set| {
        _ = std.math.mul(usize, set.dictionaries.len, @sizeOf(@TypeOf(set.dictionaries[0]))) catch return error.IntegerOverflow;
        try stable.validateAlias(output, std.mem.sliceAsBytes(set.dictionaries));
        for (set.dictionaries) |dictionary| try validateDictionary(output, dictionary);
    }
}

pub fn validate(frame: []const u8, output: []const u8, options: anytype) core.Error!void {
    try validateInputOutput(frame, output);
    try validateOptions(output, options);
}

/// An overlap can select the caller's existing fallback. Malformed geometry
/// remains an error so overflow never silently becomes a fallback decision.
pub fn conflict(frame: []const u8, output: []const u8, options: anytype) core.Error!bool {
    validate(frame, output, options) catch |err| switch (err) {
        error.InvalidBlockPlan => return true,
        else => return err,
    };
    return false;
}

const TestPrepared = struct {
    table: [48]u8 = @splat(0x5a),
    metadata: [16]u8 = @splat(0xa5),
};

const TestDictionary = struct {
    content: []const u8 = &.{},
    standard_bytes: ?[]const u8 = null,
    prepared: ?*const TestPrepared = null,
};

const TestSet = struct {
    dictionaries: []const TestDictionary,
};

const TestOptions = struct {
    dictionary: ?TestDictionary = null,
    dictionary_set: ?TestSet = null,
};

test "Zstd borrow admission checks frame overlap and accepts disjoint or empty slices" {
    const storage: [32]u8 = @splat(0x5a);
    try std.testing.expectError(error.InvalidBlockPlan, validateInputOutput(storage[0..16], storage[8..24]));
    try std.testing.expectError(error.InvalidBlockPlan, validateInputOutput(storage[8..24], storage[0..16]));
    try validateInputOutput(storage[0..16], storage[16..]);
    try validateInputOutput(storage[0..0], storage[0..16]);
    try validateInputOutput(storage[0..16], storage[8..8]);
    try validateInputOutput(storage[0..0], storage[0..0]);
    try validate(storage[0..16], storage[16..], TestOptions{});
}

test "Zstd borrow admission preserves dictionary content and full standard bytes" {
    const storage: [32]u8 = @splat(0x5a);
    const content_dictionary: TestDictionary = .{ .content = storage[8..16] };
    try std.testing.expectError(error.InvalidBlockPlan, validateDictionary(storage[12..20], content_dictionary));
    try validateDictionary(storage[16..], content_dictionary);
    const full_dictionary: TestDictionary = .{
        .content = storage[16..],
        .standard_bytes = &storage,
    };
    // The entropy/header borrow remains protected outside the content suffix.
    try std.testing.expectError(error.InvalidBlockPlan, validateDictionary(storage[0..1], full_dictionary));
    try std.testing.expectError(error.InvalidBlockPlan, validateOptions(storage[0..1], TestOptions{ .dictionary = full_dictionary }));
}

test "Zstd borrow admission preserves every byte of prepared dictionary objects" {
    const prepared: TestPrepared = .{};
    const dictionary: TestDictionary = .{ .content = "prefix", .prepared = &prepared };
    const object_bytes = std.mem.asBytes(&prepared);
    try std.testing.expectError(error.InvalidBlockPlan, validateDictionary(object_bytes[0..1], dictionary));
    try std.testing.expectError(error.InvalidBlockPlan, validateDictionary(object_bytes[object_bytes.len - 1 ..], dictionary));
    try validateDictionary(object_bytes[0..0], dictionary);
    try validateDictionary("independent output", dictionary);
}

test "Zstd borrow admission preserves catalog descriptors and unselected dictionaries" {
    const storage: [32]u8 = @splat(0x5a);
    const catalog = [_]TestDictionary{
        .{ .content = "selected prefix" },
        .{ .content = storage[8..16] },
    };
    const options: TestOptions = .{
        .dictionary = catalog[0],
        .dictionary_set = .{ .dictionaries = &catalog },
    };
    const descriptor_bytes = std.mem.sliceAsBytes(catalog[0..]);
    try std.testing.expectError(error.InvalidBlockPlan, validateOptions(descriptor_bytes[descriptor_bytes.len - 1 ..], options));
    try std.testing.expectError(error.InvalidBlockPlan, validateOptions(storage[12..20], options));
    try validateOptions(storage[16..], options);
    try validateOptions(storage[0..0], options);
}

test "Zstd borrow admission checks catalog byte overflow before descriptor dereference" {
    // The pointer has no readable object behind it. Only its length and element
    // type may be examined: checked multiplication must fail before any load or
    // sliceAsBytes multiplication can occur.
    const unreadable: [*]const TestDictionary = @ptrFromInt(@alignOf(TestDictionary));
    const huge_length = std.math.maxInt(usize) / @sizeOf(TestDictionary) + 1;
    const options: TestOptions = .{ .dictionary_set = .{ .dictionaries = unreadable[0..huge_length] } };
    try std.testing.expectError(error.IntegerOverflow, validateOptions("output", options));
    try std.testing.expectError(error.IntegerOverflow, validate("frame", "output", options));
    try std.testing.expectError(error.IntegerOverflow, conflict("frame", "output", options));
}

test "Zstd borrow admission conflict absorbs only overlap errors" {
    const storage: [32]u8 = @splat(0x5a);
    try std.testing.expect(try conflict(storage[0..16], storage[8..24], TestOptions{}));
    try std.testing.expect(!try conflict(storage[0..16], storage[16..], TestOptions{}));
    try std.testing.expect(!try conflict(storage[0..0], storage[0..0], TestOptions{}));
    const dictionary_options: TestOptions = .{ .dictionary = .{ .content = storage[8..16] } };
    try std.testing.expect(try conflict("frame", storage[12..20], dictionary_options));
}
