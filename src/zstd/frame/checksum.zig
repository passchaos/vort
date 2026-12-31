const std = @import("std");

/// Ignoring a content checksum changes only its comparison. Callers still
/// parse the entire footer before this check and preserve all other policies.
pub fn validate(expected: u32, actual: u32, ignore: bool) error{ChecksumMismatch}!void {
    if (!ignore and expected != actual) return error.ChecksumMismatch;
}

pub fn consumeFooter(frame: []const u8, offset: *usize, decoded: []const u8, ignore: bool) error{ TruncatedFrame, ChecksumMismatch }!void {
    if (offset.* > frame.len) return error.TruncatedFrame;
    if (frame.len - offset.* < 4) return error.TruncatedFrame;
    const expected = std.mem.readInt(u32, frame[offset.*..][0..4], .little);
    if (!ignore) {
        const actual: u32 = @truncate(std.hash.XxHash64.hash(0, decoded));
        try validate(expected, actual, false);
    }
    offset.* += 4;
}

pub fn consumeFooterHashed(frame: []const u8, offset: *usize, actual: u32, ignore: bool) error{ TruncatedFrame, ChecksumMismatch }!void {
    if (offset.* > frame.len) return error.TruncatedFrame;
    if (frame.len - offset.* < 4) return error.TruncatedFrame;
    const expected = std.mem.readInt(u32, frame[offset.*..][0..4], .little);
    try validate(expected, actual, ignore);
    offset.* += 4;
}

test "Zstd checksum footer rejects invalid offsets without advancing cursor" {
    const frame = [_]u8{ 0, 0, 0, 0 };
    for ([_]bool{ false, true }) |ignore| {
        for ([_]usize{ frame.len + 1, std.math.maxInt(usize) }) |invalid| {
            var offset = invalid;
            try std.testing.expectError(error.TruncatedFrame, consumeFooter(&frame, &offset, "payload", ignore));
            try std.testing.expectEqual(invalid, offset);
            try std.testing.expectError(error.TruncatedFrame, consumeFooterHashed(&frame, &offset, 0, ignore));
            try std.testing.expectEqual(invalid, offset);
        }
    }
}

test "Zstd consumeFooterHashed validates matching and ignored checksums" {
    const payload = "incremental block checksum payload";
    const digest: u32 = @truncate(std.hash.XxHash64.hash(0, payload));
    var frame: [4]u8 = undefined;
    std.mem.writeInt(u32, &frame, digest, .little);

    var off: usize = 0;
    try consumeFooterHashed(&frame, &off, digest, false);
    try std.testing.expectEqual(@as(usize, 4), off);

    off = 0;
    try std.testing.expectError(error.ChecksumMismatch, consumeFooterHashed(&frame, &off, digest ^ 1, false));
    try std.testing.expectEqual(@as(usize, 0), off);

    off = 0;
    try consumeFooterHashed(&frame, &off, digest ^ 1, true);
    try std.testing.expectEqual(@as(usize, 4), off);

    off = 0;
    try consumeFooter(&frame, &off, "different payload", true);
    try std.testing.expectEqual(@as(usize, 4), off);
}
