//! Execute a validated sequence block using an already initialized history prefix.
const match_copy = @import("../sequence/match_copy.zig");

pub fn execute(
    block: []const u8,
    section: anytype,
    output: []u8,
    prefix: usize,
    earlier: []const u8,
    tables: anytype,
    cursor: anytype,
    comptime decode_huffman: anytype,
    comptime next_sequence: anytype,
) !bool {
    if (prefix > output.len or section.regenerated_size > output.len - prefix) return false;
    const tail = output[output.len - section.regenerated_size ..];
    const literals: []const u8 = switch (section.kind) {
        .raw => block[section.literal_payload_offset..][0..tail.len],
        .rle => blk: {
            if (tail.len != 0) @memset(tail, block[section.literal_payload_offset]);
            break :blk tail;
        },
        .compressed, .treeless => blk: {
            try decode_huffman(block, section, tail);
            break :blk tail;
        },
    };

    // The distance from the write cursor to the next tail literal equals the
    // number of match bytes left in this block. Exact match copies preserve
    // unread literals; literal copies may overlap and always move toward lower
    // addresses when the literals reside in the output.
    var matches_left = output.len - prefix - literals.len;
    var used: usize = 0;
    var written = prefix;
    while (cursor.remaining != 0) {
        const sequence = try @call(.always_inline, next_sequence, .{ tables, cursor });
        if (sequence.literal_len > literals.len - used or sequence.match_len > matches_left)
            return false;
        if (sequence.literal_len != 0) {
            @memmove(output[written..][0..sequence.literal_len], literals[used..][0..sequence.literal_len]);
            written += sequence.literal_len;
            used += sequence.literal_len;
        }
        if (sequence.match_offset == 0) return false;
        if (sequence.match_offset <= written) {
            match_copy.append(output, &written, written - sequence.match_offset, sequence.match_len);
        } else {
            @branchHint(.unlikely);
            if (!copyFromEarlier(earlier, output, &written, sequence.match_offset, sequence.match_len)) return false;
        }
        matches_left -= sequence.match_len;
    }
    if (matches_left != 0) return false;
    @memmove(output[written..], literals[used..]);
    return true;
}

// A match starts before the contiguous prefix. Copy exactly the portion in
// the older span, then let the normal LZ expansion consume the prefix.
noinline fn copyFromEarlier(earlier: []const u8, output: []u8, written: *usize, distance: usize, length: usize) bool {
    const back = distance - written.*;
    if (back > earlier.len) return false;
    const seed = @min(length, back);
    @memcpy(output[written.*..][0..seed], earlier[earlier.len - back ..][0..seed]);
    written.* += seed;
    if (seed < length)
        match_copy.append(output, written, written.* - distance, length - seed);
    return true;
}
