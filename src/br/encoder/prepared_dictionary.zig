//! Caller-owned, immutable indices for a compound Brotli dictionary.
const std = @import("std");
const core = @import("../../core.zig");
const shared = @import("../shared_dictionary.zig");
const serialized_dict = @import("../serialized_dictionary.zig");
const compound_matcher = @import("compound_dictionary_matcher.zig");
const serialized_matcher = @import("serialized_dictionary_matcher.zig");
const rangesOverlap = @import("../decode/alias.zig").overlaps;

pub const PreparedEncodeDictionary = struct {
    raw_prefixes: [shared.max_raw_prefixes][]const u8 = undefined,
    raw_count: usize,
    serialized_view: ?*const serialized_dict.Dictionary,
    append_serialized_prefix: bool,
    compound: compound_matcher.Matcher,
    serialized: serialized_matcher.Matcher,

    pub const Error = core.Error || std.mem.Allocator.Error;

    /// Own matching indices and the RAW attachment descriptors. Borrow the
    /// RAW bytes, serialized view and its backing bytes for the owner's lifetime.
    pub fn init(allocator: std.mem.Allocator, descriptor: shared.Dictionary) Error!PreparedEncodeDictionary {
        descriptor.validate() catch |err| return mapError(err);
        var self: PreparedEncodeDictionary = .{
            .raw_count = descriptor.raw_prefixes.len,
            .serialized_view = descriptor.serialized,
            .append_serialized_prefix = descriptor.append_serialized_prefix,
            .compound = compound_matcher.Matcher.init(allocator),
            .serialized = serialized_matcher.Matcher.init(allocator),
        };
        errdefer self.deinit();
        @memcpy(self.raw_prefixes[0..self.raw_count], descriptor.raw_prefixes);
        self.compound.prepare(descriptor) catch |err| return mapError(err);
        if (descriptor.hasSerializedStatic())
            self.serialized.prepare(descriptor.serialized.?) catch |err| return mapError(err);
        return self;
    }

    pub fn deinit(self: *PreparedEncodeDictionary) void {
        self.serialized.deinit();
        self.compound.deinit();
        self.* = undefined;
    }

    /// The wire dictionary descriptor, also suitable for decoding.
    pub fn dictionary(self: *const PreparedEncodeDictionary) shared.Dictionary {
        return .{
            .raw_prefixes = self.raw_prefixes[0..self.raw_count],
            .serialized = self.serialized_view,
            .append_serialized_prefix = self.append_serialized_prefix,
        };
    }

    /// Attach to an encoder. Keep the owner at a stable address until all
    /// users of this view finish and release it.
    pub fn view(self: *const PreparedEncodeDictionary) shared.Dictionary {
        var descriptor = self.dictionary();
        descriptor.prepared = self;
        return descriptor;
    }

    /// Bytes of retained index storage allocated by preparation.
    pub fn retainedCapacity(self: *const PreparedEncodeDictionary) usize {
        return self.compound.retainedCapacity() + self.serialized.retainedCapacity();
    }

    pub fn matches(self: *const PreparedEncodeDictionary, descriptor: shared.Dictionary) bool {
        if (descriptor.raw_prefixes.len != self.raw_count or
            descriptor.serialized != self.serialized_view or
            descriptor.append_serialized_prefix != self.append_serialized_prefix) return false;
        for (descriptor.raw_prefixes, self.raw_prefixes[0..self.raw_count]) |incoming, expected|
            if (incoming.len != expected.len or incoming.ptr != expected.ptr) return false;
        return true;
    }

    /// All memory that must stay readable while this prepared index is live.
    pub fn overlaps(self: *const PreparedEncodeDictionary, span: []const u8) bool {
        if (rangesOverlap(span, std.mem.asBytes(self)) or
            rangesOverlap(span, std.mem.sliceAsBytes(self.compound.buckets)) or
            rangesOverlap(span, std.mem.sliceAsBytes(self.serialized.heads)) or
            rangesOverlap(span, std.mem.sliceAsBytes(self.serialized.entries))) return true;
        for (self.raw_prefixes[0..self.raw_count]) |prefix| {
            if (rangesOverlap(span, prefix)) return true;
        }
        if (self.serialized_view) |parsed|
            return rangesOverlap(span, std.mem.asBytes(parsed)) or rangesOverlap(span, parsed.encoded);
        return false;
    }
};

fn mapError(err: anyerror) PreparedEncodeDictionary.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow => error.IntegerOverflow,
        else => error.InvalidBlockPlan,
    };
}
