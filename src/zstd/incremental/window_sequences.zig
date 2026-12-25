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

/// Generate a whole sequence block into free space when its decoded length is
/// not known in advance, which is the case when a speculative generation may
/// not first run the block preflight. Literals are decoded once into `literals`
/// (at least `section.regenerated_size` bytes, disjoint from `output`), matches
/// expand inside `output` or seed from `earlier`, and the loop ends when the
/// sequence cursor is exhausted rather than at a pre-computed length. Returns
/// the bytes written, or null when the block does not fit or is malformed, so a
/// caller can discard the region and re-run its checked path unchanged.
pub fn executeIntoFreeSpace(
    block: []const u8,
    section: anytype,
    output: []u8,
    literals: []u8,
    history: []u8,
    history_oldest: usize,
    tables: anytype,
    cursor: anytype,
    comptime decode_huffman: anytype,
    comptime next_sequence: anytype,
) !?usize {
    if (section.regenerated_size > literals.len) return null;
    const literal_bytes = literals[0..section.regenerated_size];
    switch (section.kind) {
        .raw => {
            if (section.literal_payload_offset > block.len or
                block.len - section.literal_payload_offset < literal_bytes.len) return null;
            @memcpy(literal_bytes, block[section.literal_payload_offset..][0..literal_bytes.len]);
        },
        .rle => {
            // An empty RLE run has no payload byte at all.
            if (literal_bytes.len != 0) {
                if (section.literal_payload_offset >= block.len) return null;
                @memset(literal_bytes, block[section.literal_payload_offset]);
            }
        },
        .compressed, .treeless => try decode_huffman(block, section, literal_bytes),
    }
    var used: usize = 0;
    var written: usize = 0;
    while (cursor.remaining != 0) {
        const sequence = try @call(.always_inline, next_sequence, .{ tables, cursor });
        if (sequence.literal_len > literal_bytes.len - used) return null;
        if (sequence.literal_len > output.len - written) return null;
        if (sequence.literal_len != 0) {
            @memcpy(output[written..][0..sequence.literal_len], literal_bytes[used..][0..sequence.literal_len]);
            written += sequence.literal_len;
            used += sequence.literal_len;
        }
        if (sequence.match_offset == 0) return null;
        if (sequence.match_len > output.len - written) return null;
        if (sequence.match_offset <= written) {
            match_copy.append(output, &written, written - sequence.match_offset, sequence.match_len);
        } else {
            @branchHint(.unlikely);
            const seeded = if (history_oldest == 0)
                copyFromEarlier(history, output, &written, sequence.match_offset, sequence.match_len)
            else
                copyFromRing(history, history_oldest, output, &written, sequence.match_offset, sequence.match_len);
            if (!seeded) return null;
        }
    }
    const tail = literal_bytes.len - used;
    if (tail > output.len - written) return null;
    @memcpy(output[written..][0..tail], literal_bytes[used..]);
    written += tail;
    return written;
}

/// A match whose source starts in the live window while that window is held as
/// a ring: the seed may come from either physical span.
fn copyFromRing(history: []u8, oldest: usize, output: []u8, written: *usize, distance: usize, length: usize) bool {
    if (oldest >= history.len) return false;
    const current = written.*;
    const available = history.len + current;
    if (distance == 0 or distance > available) return false;
    const back = distance - current;
    if (back > history.len) return false;
    const ring_pos = (history.len + oldest - (back % history.len)) % history.len;
    var left = @min(length, back);
    var at = ring_pos;
    while (left != 0) {
        output[written.*] = history[at];
        written.* += 1;
        at = if (at + 1 == history.len) 0 else at + 1;
        left -= 1;
    }
    const remaining = length - @min(length, back);
    if (remaining != 0) match_copy.append(output, written, written.* - distance, remaining);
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
