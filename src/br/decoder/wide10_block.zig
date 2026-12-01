//! Block-switch state transitions shared only by the isolated wide10 payload.
const types = @import("decode_types.zig");
const block_length = @import("../format/block_length.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;

pub fn switchBlock(
    comptime max_block_types: usize,
    block: *types.BlockSwitchState(max_block_types),
    reader: *FastReader,
) types.Error!void {
    if (block.block_type_count <= 1) return error.CorruptFrame;
    const symbol = try block.type_tree.decode(reader);
    var block_type: u16 = switch (symbol) {
        0 => block.previous_type,
        1 => block.current_type + 1,
        else => symbol - 2,
    };
    if (block_type >= block.block_type_count) block_type -= block.block_type_count;
    // Preserve the committed type transition if reading the new length fails.
    block.previous_type = block.current_type;
    block.current_type = block_type;
    block.remaining = try readBlockLength(&block.length_tree, reader);
}

fn readBlockLength(prefix: *const types.PrefixCode(26), reader: *FastReader) types.Error!usize {
    const symbol = try prefix.decode(reader);
    if (symbol >= block_length.specs.len) return error.InvalidHuffmanCode;
    const spec = block_length.specs[symbol];
    const extra = try reader.readBits(usize, spec.extra_bits);
    return spec.base + extra;
}
