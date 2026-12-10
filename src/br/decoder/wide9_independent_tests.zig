//! The retained dependent specialization is an exact state/progress oracle.
const std = @import("std");
const S = @import("../../br.zig").BrTestSupport.Wide9Independent;
const allocator = std.testing.allocator;
const tree_count = 80;
const packed_tree = tree_count - 1;

fn widen(header: *S.Header) void {
    for (header.literal_tree_count..S.inline_trees) |index| header.literal_trees[index] = .{ .single_symbol = 0 };
    for (S.inline_trees..tree_count) |index| header.packed_literal_trees[index - S.inline_trees] = S.pack(&.{ .single_symbol = 0 });
    header.packed_literal_trees[packed_tree - S.inline_trees] = S.pack(&header.literal_trees[0]);
    for (header.literal_context_map[0 .. @as(usize, header.literal_block.block_type_count) * 64]) |*index|
        if (index.* == 0) {
            index.* = packed_tree;
        };
    header.literal_tree_count = tree_count;
}

fn compare(header: *const S.Header, old_header: *S.Header, new_header: *S.Header, source: S.Reader, window: u5, end: usize) !void {
    old_header.* = header.*;
    new_header.* = header.*;
    var old_reader = source;
    var new_reader = source;
    var old_output: [32]u8 = @splat(0xa5);
    var new_output: [32]u8 = @splat(0xa5);
    var old_written: usize = 0;
    var new_written: usize = 0;
    var old_distances = S.initial_distances;
    var new_distances = S.initial_distances;
    S.reference(true);
    const expected = S.decode(128, &old_reader, old_output[0..end], &old_written, end, &old_distances, window, old_header);
    try std.testing.expectEqual(@as(usize, 0), S.entries());
    S.reference(false);
    const actual = S.decode(128, &new_reader, new_output[0..end], &new_written, end, &new_distances, window, new_header);
    try std.testing.expectEqual(@as(usize, @intFromBool(S.independent(header))), S.entries());
    if (expected) |_| {
        try actual;
    } else |err| try std.testing.expectError(err, actual);
    try std.testing.expectEqual(old_written, new_written);
    try std.testing.expect(new_written <= end);
    try std.testing.expectEqualSlices(u8, &old_output, &new_output);
    for (new_output[end..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    try std.testing.expectEqual(old_reader.bitPosition(), new_reader.bitPosition());
    try std.testing.expectEqual(old_distances, new_distances);
    inline for (.{ "literal_block", "command_block", "distance_block" }) |field| {
        const old_state = @field(old_header, field);
        const new_state = @field(new_header, field);
        try std.testing.expectEqual(old_state.current_type, new_state.current_type);
        try std.testing.expectEqual(old_state.previous_type, new_state.previous_type);
        try std.testing.expectEqual(old_state.remaining, new_state.remaining);
    }
}

pub fn transitions() !void {
    defer S.reference(false);
    const header = try allocator.create(S.Header);
    defer allocator.destroy(header);
    const old_header = try allocator.create(S.Header);
    defer allocator.destroy(old_header);
    const new_header = try allocator.create(S.Header);
    defer allocator.destroy(new_header);
    const fixtures = [_]S.Fixtures.CompressedCopyFixture{
        .implicit_last,   .short,                 .regular,        .literal_context,               .distance_context,
        .command_switch,  .command_switch_three,  .literal_switch, .literal_switch_complex_length, .literal_switch_three,
        .distance_switch, .distance_switch_three,
    };
    var independent_cases: usize = 0;
    var dependent_cases: usize = 0;
    for (fixtures) |fixture| {
        const encoded = try S.Fixtures.encodeCompressedCopyFixture(allocator, fixture);
        defer allocator.free(encoded);
        var reader = S.Reader.init(encoded);
        const window = try S.readWindow(&reader);
        const block = (try S.readMeta(&reader)).compressed;
        try S.readHeader(&reader, header);
        widen(header);
        if (S.independent(header)) {
            independent_cases += 1;
            // Map independence makes context modes irrelevant to this fixture.
            for (header.literal_context_modes[0..header.literal_block.block_type_count], 0..) |*mode, index| mode.* = @intCast((index + independent_cases) % 4);
        } else dependent_cases += 1;
        const payload_start: usize = @intCast(reader.bitPosition());
        const truncations = encoded.len * 8 - payload_start + 1;
        for (0..truncations + block.decoded_len) |case| {
            var source = reader;
            const end = if (case < truncations) block.decoded_len else case - truncations;
            if (case < truncations) source.bit_len = payload_start + case;
            try compare(header, old_header, new_header, source, window, end);
        }
    }
    try std.testing.expect(independent_cases != 0 and dependent_cases != 0);
}

pub fn longCodes() !void {
    defer S.reference(false);
    const header = try allocator.create(S.Header);
    defer allocator.destroy(header);
    const old_header = try allocator.create(S.Header);
    defer allocator.destroy(old_header);
    const new_header = try allocator.create(S.Header);
    defer allocator.destroy(new_header);
    const fixture = try S.Fixtures.encodeCompressedCopyFixture(allocator, .regular);
    defer allocator.free(fixture);
    const command = S.commandEntry(5, 2).?;
    for ([_]u4{ 9, 10, 11, 15 }) |max_bits| {
        var source = S.Reader.init(fixture);
        _ = try S.readWindow(&source);
        _ = try S.readMeta(&source);
        try S.readHeader(&source, header);
        widen(header);
        var lengths: [256]u4 = @splat(0);
        for (0..max_bits - 1) |index| lengths[index] = @intCast(index + 1);
        lengths[254] = max_bits;
        lengths[255] = max_bits;
        const tree: S.Prefix = .{ .table = try S.Huffman.init(&lengths) };
        header.packed_literal_trees[packed_tree - S.inline_trees] = S.pack(&tree);
        @memset(header.literal_context_map[0..64], packed_tree);
        header.insert_copy_trees[0] = .{ .single_symbol = command.symbol };
        const symbols = [_]u16{ 254, 255, 0, 254, 255 };
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        var writer = S.Writer{ .out = &bytes };
        try S.writeExtras(allocator, &writer, command, symbols.len, 2);
        const encoder = try S.Huffman.Encoder.init(&lengths);
        for (symbols) |symbol| try writer.writeBits(allocator, encoder.codes[symbol], encoder.bits[symbol]);
        const payload_bits = bytes.items.len * 8 - (if (writer.bit_index == 0) @as(usize, 0) else 8 - @as(usize, writer.bit_index));
        const padded = try allocator.alloc(u8, bytes.items.len + 16);
        defer allocator.free(padded);
        @memcpy(padded[0..bytes.items.len], bytes.items);
        @memset(padded[bytes.items.len..], 0x5a);
        for (0..payload_bits + 2) |case| {
            const bit_len = if (case > payload_bits) padded.len * 8 else case;
            try compare(header, old_header, new_header, S.Reader.initBitLength(padded, bit_len), S.window, symbols.len);
        }
    }
}
