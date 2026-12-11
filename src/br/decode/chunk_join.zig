//! Checked, allocation-free joining of borrowed compressed chunks. Preflight
//! finishes before the first write; descriptors and decode borrows stay live.
const std = @import("std");
const core = @import("../../core.zig");
const BitReader = @import("../../bitstream.zig").BitReader;
const alias = @import("alias.zig");
const window = @import("window.zig");
const shared = @import("../shared_dictionary.zig");

pub const Error = error{ IntegerOverflow, OutputTooSmall, InvalidBlockPlan, CorruptFrame };

pub const PreflightBorrows = struct {
    history: []const u8,
    output: []const u8,
    profile: []const u8 = &.{},
    decoder: []const u8 = &.{},
    prior_output: []const u8 = &.{},
};

/// Check every writable preflight borrow before joining or recording progress.
/// An eager reset may reuse its previous destination, but neither history nor
/// the compressed join may overwrite previously published data.
pub fn validatePreflight(chunks: []const []const u8, scratch: []u8, dictionary: shared.Dictionary, borrows: PreflightBorrows) Error!void {
    const b = borrows;
    try validateObserver(chunks, scratch, &.{ b.history, b.output, b.decoder, b.prior_output }, dictionary, b.profile);
    try validateObserver(chunks, scratch, &.{ b.output, b.decoder, b.prior_output }, dictionary, b.history);
    try validateObserver(chunks, scratch, &.{b.decoder}, dictionary, b.output);
    try validateObserver(chunks, scratch, &.{b.prior_output}, dictionary, b.decoder);
}

pub fn join(chunks: []const []const u8, scratch: []u8, protected: []const []const u8, dictionary: shared.Dictionary) Error![]const u8 {
    return joinChecked(chunks, scratch, protected, dictionary, null);
}

pub const WindowLimit = struct {
    maximum: u5,
    allow_large: bool,
    error_offset: ?*?usize = null,
};

pub fn joinWithWindowLimit(chunks: []const []const u8, scratch: []u8, protected: []const []const u8, dictionary: shared.Dictionary, limit: WindowLimit) core.Error![]const u8 {
    return joinChecked(chunks, scratch, protected, dictionary, limit);
}

fn joinChecked(chunks: []const []const u8, scratch: []u8, protected: []const []const u8, dictionary: shared.Dictionary, limit: anytype) (if (@TypeOf(limit) == @TypeOf(null)) Error else core.Error)![]const u8 {
    // Check both table extents before reading their first descriptor. In
    // particular, sliceAsBytes must not perform an unchecked multiplication.
    const chunk_table = try descriptorBytes(chunks);
    const protected_table = try descriptorBytes(protected);
    var total: usize = 0;
    for (chunks) |chunk| total = std.math.add(usize, total, chunk.len) catch return error.IntegerOverflow;
    if (scratch.len < total) return error.OutputTooSmall;
    const joined = scratch[0..total];
    if (alias.overlaps(joined, chunk_table) or alias.overlaps(joined, protected_table)) return error.InvalidBlockPlan;
    for (protected) |span| if (alias.overlaps(joined, span)) return error.InvalidBlockPlan;

    // Preserve the scalar dictionary validator's public decode error mapping,
    // but reject an invalid RAW count before touching its descriptor array.
    const raw_count = std.math.add(usize, dictionary.raw_prefixes.len, @intFromBool(if (dictionary.serialized) |view| view.raw_prefix.len != 0 else false)) catch return error.IntegerOverflow;
    if (raw_count > shared.max_raw_prefixes) return error.CorruptFrame;
    dictionary.validate() catch |err| switch (err) {
        error.IntegerOverflow => return error.IntegerOverflow,
        else => return error.CorruptFrame,
    };
    if (dictionary.serialized) |view| {
        if (!alias.serializedCountsSafe(view)) return error.CorruptFrame;
    }
    if (try dictionaryOverlaps(joined, dictionary)) return error.InvalidBlockPlan;

    // A current chunk can move within its own destination. Earlier writes
    // must not touch that chunk's source, however. Track the envelope between
    // the first and last actual write: leading/trailing identity chunks do
    // not create hazards, and an all-identity join remains a no-op. Gaps inside
    // that envelope are conservatively protected without per-chunk storage.
    var first_write: ?usize = null;
    var last_write: usize = 0;
    var offset: usize = 0;
    for (chunks) |chunk| {
        if (first_write) |first| {
            if (alias.overlaps(joined[first..last_write], chunk)) return error.InvalidBlockPlan;
        }
        if (chunk.len != 0 and chunk.ptr != joined[offset..].ptr) {
            if (first_write == null) first_write = offset;
            last_write = offset + chunk.len;
        }
        offset += chunk.len;
    }

    if (comptime @TypeOf(limit) != @TypeOf(null)) {
        // Both window encodings fit in two bytes. Validate from the source
        // slices before an admitted join can overwrite any scratch capacity.
        var prefix: [2]u8 = undefined;
        var len: usize = 0;
        for (chunks) |chunk| {
            const take = @min(prefix.len - len, chunk.len);
            @memcpy(prefix[len..][0..take], chunk[0..take]);
            len += take;
            if (len == prefix.len) break;
        }
        var reader = BitReader.init(prefix[0..len]);
        errdefer if (limit.error_offset) |offset_ptr| {
            offset_ptr.* = reader.byteOffset();
        };
        try window.admit(try window.read(&reader, limit.allow_large), limit.maximum);
    }

    offset = 0;
    for (chunks) |chunk| {
        move(joined[offset..][0..chunk.len], chunk);
        offset += chunk.len;
    }
    return joined;
}

/// Check an observer binding before its first write. This pass only compares
/// borrow geometry; ordinary scalar validation and short-scratch precedence
/// remain in join. Unsafe dictionary counts exclude descriptor traversal here.
pub fn validateObserver(chunks: []const []const u8, scratch: []u8, protected: []const []const u8, dictionary: shared.Dictionary, observer_span: []const u8) Error!void {
    if (observer_span.len == 0) return;
    const chunk_table = try descriptorBytes(chunks);
    const protected_table = try descriptorBytes(protected);
    if (alias.overlaps(observer_span, chunk_table) or alias.overlaps(observer_span, protected_table)) return error.InvalidBlockPlan;
    var total: usize = 0;
    for (chunks) |chunk| total = std.math.add(usize, total, chunk.len) catch return error.IntegerOverflow;
    if (alias.overlaps(observer_span, scratch[0..@min(total, scratch.len)])) return error.InvalidBlockPlan;
    for (chunks) |chunk| if (alias.overlaps(observer_span, chunk)) return error.InvalidBlockPlan;
    for (protected) |span| if (alias.overlaps(observer_span, span)) return error.InvalidBlockPlan;
    if (try dictionaryOverlaps(observer_span, dictionary)) return error.InvalidBlockPlan;
}

fn dictionaryOverlaps(span: []const u8, dictionary: shared.Dictionary) Error!bool {
    // An excessive count is rejected by scalar validation in join. Protect a
    // representable descriptor-table span without traversing a forged array;
    // unrepresentable invalid counts retain their later scalar error mapping.
    const raw_table_len: ?usize = std.math.mul(usize, dictionary.raw_prefixes.len, @sizeOf([]const u8)) catch null;
    if (raw_table_len) |len| {
        const table = @as([*]const u8, @ptrCast(dictionary.raw_prefixes.ptr))[0..len];
        if (alias.overlaps(span, table)) return true;
    }
    if (dictionary.raw_prefixes.len <= shared.max_raw_prefixes) {
        for (dictionary.raw_prefixes) |prefix| if (alias.overlaps(span, prefix)) return true;
    }
    if (dictionary.serialized) |view| if (alias.serializedDictionaryOverlaps(span, view)) return true;
    return false;
}

fn descriptorBytes(descriptors: []const []const u8) Error![]const u8 {
    const len = std.math.mul(usize, descriptors.len, @sizeOf([]const u8)) catch return error.IntegerOverflow;
    return @as([*]const u8, @ptrCast(descriptors.ptr))[0..len];
}

fn move(destination: []u8, source: []const u8) void {
    if (source.len == 0 or destination.ptr == source.ptr) return;
    if (!alias.overlaps(destination, source)) {
        @memcpy(destination, source);
    } else if (@intFromPtr(destination.ptr) < @intFromPtr(source.ptr)) {
        std.mem.copyForwards(u8, destination, source);
    } else {
        std.mem.copyBackwards(u8, destination, source);
    }
}

test "Brotli compressed chunk join borrow contracts" {
    try @import("tests/chunk_borrows.zig").joinContracts();
}
