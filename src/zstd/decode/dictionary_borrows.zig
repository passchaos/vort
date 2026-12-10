//! Storage borrowed from configured dictionaries for a complete decode.
const std = @import("std");
const overlaps = @import("stable_output.zig").overlaps;

fn dictionaryOverlaps(destination: []const u8, dictionary: anytype) bool {
    if (overlaps(destination, dictionary.content)) return true;
    if (dictionary.standard_bytes) |bytes| if (overlaps(destination, bytes)) return true;
    if (dictionary.legacy_bytes) |bytes| if (overlaps(destination, bytes)) return true;
    if (dictionary.prepared) |state| if (overlaps(destination, std.mem.asBytes(state))) return true;
    return false;
}

pub fn overlapsOptions(destination: []const u8, options: anytype) error{IntegerOverflow}!bool {
    if (options.dictionary) |dictionary| if (dictionaryOverlaps(destination, dictionary)) return true;
    if (options.dictionary_set) |set| {
        _ = std.math.mul(usize, set.dictionaries.len, @sizeOf(@TypeOf(set.dictionaries[0]))) catch return error.IntegerOverflow;
        if (overlaps(destination, std.mem.sliceAsBytes(set.dictionaries))) return true;
        for (set.dictionaries) |dictionary| {
            if (dictionaryOverlaps(destination, dictionary)) return true;
        }
    }
    return false;
}
