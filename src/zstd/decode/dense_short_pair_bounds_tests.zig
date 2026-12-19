const std = @import("std");

pub fn run(comptime decodeInto: anytype) !void {
    const hex = comptime std.mem.trim(u8, @embedFile("../testdata/libzstd-all-fse-raw.frame.hex"), " \n\r\t");
    var known: [hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&known, hex);
    try std.testing.expectEqual(@as(u8, 0xa0), known[4]);
    // Retain the valid block and give it a 128 KiB window without a declared
    // size. The public caller-buffer decoder must enforce each actual extent.
    const wire = known[0..4].* ++ [_]u8{ 0, 0x38 } ++ known[9..].*;
    var expected: [80_000]u8 = undefined;
    try std.testing.expectEqual(expected.len, try decodeInto(&known, &expected));
    var guarded: [expected.len + 2]u8 = undefined;
    try std.testing.expectEqual(expected.len, try decodeInto(&wire, guarded[1..][0..expected.len]));
    try std.testing.expectEqualSlices(u8, &expected, guarded[1..][0..expected.len]);
    // Vary writable space at contiguous cut points in the repeated short
    // matches. Guards are outside the output slice supplied by the caller.
    for (0..128) |i| {
        const size = expected.len - 128 + i;
        @memset(guarded[size + 1 ..], 0xa5);
        guarded[0] = 0xa5;
        try std.testing.expectError(error.OutputTooSmall, decodeInto(&wire, guarded[1..][0..size]));
        try std.testing.expectEqual(@as(u8, 0xa5), guarded[0]);
        for (guarded[size + 1 ..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
}
