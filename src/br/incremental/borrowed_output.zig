//! Borrowed Brotli output and the decoder's history helpers.
const std = @import("std");
const core = @import("../../core.zig");
const shared = @import("../shared_dictionary.zig");
const alias = @import("../decode/alias.zig");

pub const Result = struct {
    progress: core.Progress,
    status: core.StepResult.Status,
    /// Read-only. The producing method defines the backing storage and lifetime.
    output: []const u8,
    block_boundary: bool = false,
};

pub fn writable(history: []u8, start: core.StreamCount, limit: usize) []u8 {
    if (history.len == 0) return history;
    const suffix = history[core.stream_count.ringIndex(start, history.len)..];
    return suffix[0..@min(limit, suffix.len)];
}

pub fn result(step: core.StepResult, history: []u8, start: core.StreamCount) Result {
    const output = if (step.progress.output_written == 0) &.{} else writable(history, start, step.progress.output_written);
    std.debug.assert(output.len == step.progress.output_written);
    return .{
        .progress = step.progress,
        .status = step.status,
        .output = output,
        .block_boundary = step.block_boundary,
    };
}

pub fn validate(
    input: []const u8,
    history: []const u8,
    writers: []const []const u8,
    dictionary: shared.Dictionary,
    raw_descriptors: []const []const u8,
) error{InvalidBlockPlan}!void {
    if (alias.overlaps(input, history)) return error.InvalidBlockPlan;
    for (writers, 0..) |writer, index| {
        if (alias.overlaps(input, writer) or alias.overlaps(history, writer)) return error.InvalidBlockPlan;
        for (writers[0..index]) |other|
            if (alias.overlaps(writer, other)) return error.InvalidBlockPlan;
    }
    try validateDictionary(history, writers, dictionary, raw_descriptors);
}

pub fn validateDictionary(
    history: []const u8,
    writers: []const []const u8,
    dictionary: shared.Dictionary,
    raw_descriptors: []const []const u8,
) error{InvalidBlockPlan}!void {
    if (raw_descriptors.len <= shared.max_raw_prefixes and
        overlapsWriter(std.mem.sliceAsBytes(raw_descriptors), history, writers))
        return error.InvalidBlockPlan;
    if (dictionary.raw_prefixes.len <= shared.max_raw_prefixes) {
        for (dictionary.raw_prefixes) |prefix|
            if (overlapsWriter(prefix, history, writers)) return error.InvalidBlockPlan;
    }
    if (dictionary.serialized) |view| {
        if (alias.serializedDictionaryOverlaps(history, view)) return error.InvalidBlockPlan;
        for (writers) |writer|
            if (alias.serializedDictionaryOverlaps(writer, view)) return error.InvalidBlockPlan;
    }
}

fn overlapsWriter(span: []const u8, history: []const u8, writers: []const []const u8) bool {
    if (alias.overlaps(span, history)) return true;
    for (writers) |writer| if (alias.overlaps(span, writer)) return true;
    return false;
}
