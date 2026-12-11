const std = @import("std");
const checksum = @import("../../checksum.zig");
const PreparedDictionary = @import("prepared_dictionary.zig").PreparedDictionary;

pub const Entry = struct {
    id: u32,
    bytes: []const u8,
    /// A prepared entry pairs the full DICTID with only the history suffix.
    /// Use Set.preparedEntry to preserve that pairing.
    prepared: bool = false,
};

/// Borrowed preset dictionaries keyed by RFC 1950 DICTID (Adler-32).
pub const Set = struct {
    entries: []const Entry,

    pub fn fromEntries(entries: []const Entry) Set {
        return .{ .entries = entries };
    }

    pub fn entry(bytes: []const u8) Entry {
        return .{ .id = checksum.adler32(bytes), .bytes = bytes };
    }

    /// Borrow only the prepared dictionary's history. Its complete DICTID
    /// was computed before the caller discarded the prefix.
    pub fn preparedEntry(dictionary: PreparedDictionary) Entry {
        return .{ .id = dictionary.id, .bytes = dictionary.history, .prepared = true };
    }

    /// Return the first entry's borrowed bytes for this ID.
    pub fn find(self: Set, id: u32) ?[]const u8 {
        const candidate = self.findEntry(id) orelse return null;
        return candidate.bytes;
    }

    pub fn findEntry(self: Set, id: u32) ?Entry {
        for (self.entries) |candidate|
            if (candidate.id == id) return candidate;
        return null;
    }
};

test "zlib dictionary set resolves borrowed entries" {
    const entries = [_]Entry{
        .{ .id = 1, .bytes = "one" },
        .{ .id = 2, .bytes = "two" },
    };
    const set = Set.fromEntries(&entries);
    try std.testing.expectEqualSlices(u8, "two", set.find(2).?);
    try std.testing.expectEqual(@as(?[]const u8, null), set.find(3));
}
