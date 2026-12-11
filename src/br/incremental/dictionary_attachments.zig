//! Frame-local dictionary attachments, borrowed for the current stream.
//! No pointer to the inline RAW array is retained across calls.
const std = @import("std");
const shared = @import("../shared_dictionary.zig");
const serialized = @import("../serialized_dictionary.zig");
const alias = @import("../decode/alias.zig");
const Error = error{ CorruptFrame, IntegerOverflow, InvalidBlockPlan, InvalidStreamState };

pub const Order = enum {
    /// Staged RAW prefixes precede the one serialized dictionary's prefix.
    serialized_last,
    /// Configured chunks come first, then staged prefixes in call order.
    /// One serialized attachment may provide custom words or transforms.
    call_order,
};

pub const State = struct {
    prefixes: [shared.max_raw_prefixes][]const u8 = undefined,
    len: u4 = 0,
    serialized_view: ?*const serialized.Dictionary = null,
    ordered: bool = false,

    pub fn view(self: *const State, configured: shared.Dictionary) shared.Dictionary {
        return .{
            .raw_prefixes = if (self.len == 0 and !self.ordered) configured.raw_prefixes else self.prefixes[0..self.len],
            .serialized = if (self.serialized_view) |attached| attached else configured.serialized,
            .append_serialized_prefix = !self.ordered and (configured.append_serialized_prefix or self.serialized_view != null),
        };
    }

    pub fn append(self: *State, configured: shared.Dictionary, order: Order, prefix: []const u8, writers: []const []const u8) Error!usize {
        std.debug.assert(prefix.len != 0);
        const current = self.view(configured);
        const size = try extensionSize(current, prefix.len);
        for (writers) |writer| if (alias.overlaps(prefix, writer)) return error.InvalidBlockPlan;

        if (order == .call_order) {
            self.appendInOrder(current, prefix);
            return size;
        }
        const slot = current.raw_prefixes.len;
        if (self.len == 0) @memmove(self.prefixes[0..slot], current.raw_prefixes);
        self.prefixes[slot] = prefix;
        self.len = @intCast(slot + 1);
        return size;
    }

    pub fn attachSerialized(self: *State, configured: shared.Dictionary, order: Order, dictionary: *const serialized.Dictionary, writers: []const []const u8) Error!usize {
        const current = self.view(configured);
        if (order == .serialized_last and current.serialized != null) return error.InvalidStreamState;
        if (!alias.serializedCountsSafe(dictionary)) return error.CorruptFrame;
        const has_static = dictionary.word_list_count != 0 or dictionary.transform_list_count != 0;
        if (order == .call_order and has_static and current.hasSerializedStatic()) return error.InvalidStreamState;
        const size = try extensionSize(current, dictionary.raw_prefix.len);
        for (writers) |writer| if (alias.serializedDictionaryOverlaps(writer, dictionary)) return error.InvalidBlockPlan;

        if (order == .call_order) {
            self.appendInOrder(current, dictionary.raw_prefix);
            if (has_static) self.serialized_view = dictionary;
        } else {
            self.serialized_view = dictionary;
        }
        return size;
    }

    fn appendInOrder(self: *State, current: shared.Dictionary, prefix: []const u8) void {
        if (!self.ordered) {
            const raw_len = current.raw_prefixes.len;
            const embedded = current.compoundChunk(raw_len);
            @memmove(self.prefixes[0..raw_len], current.raw_prefixes);
            self.len = @intCast(raw_len);
            if (embedded) |chunk| {
                self.prefixes[self.len] = chunk;
                self.len += 1;
            }
            self.ordered = true;
        }
        if (prefix.len != 0) {
            self.prefixes[self.len] = prefix;
            self.len += 1;
        }
    }
};

fn extensionSize(dictionary: shared.Dictionary, additional: usize) Error!usize {
    const old = try dictionarySize(dictionary);
    if (additional == 0) return old;
    if (dictionary.compoundChunkCount() == shared.max_raw_prefixes) return error.CorruptFrame;
    const size = std.math.add(usize, old, additional) catch return error.IntegerOverflow;
    if (size > shared.max_raw_size) return error.CorruptFrame;
    return size;
}

fn dictionarySize(dictionary: shared.Dictionary) Error!usize {
    return dictionary.totalSize() catch |err| switch (err) {
        error.IntegerOverflow => error.IntegerOverflow,
        error.TooManyRawPrefixes, error.RawDictionaryTooLarge => error.CorruptFrame,
    };
}
