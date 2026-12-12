//! Chronological match history for the raw core and its wrapper encoders.
const borrows = @import("step_borrows.zig");

const Suffix = struct {
    previous: []const u8,
    buffered: []const u8,

    fn len(self: Suffix) usize {
        return self.previous.len + self.buffered.len;
    }
};

fn suffix(raw: anytype, window: usize) Suffix {
    const plain = raw.plain.items;
    const buffered = plain[plain.len - @min(plain.len, window) ..];
    const previous = if (raw.history.items.len == 0 and raw.dictionary_available)
        raw.dictionary
    else
        raw.history.items;
    const keep = @min(previous.len, window - buffered.len);
    return .{ .previous = previous[previous.len - keep ..], .buffered = buffered };
}

pub fn length(raw: anytype, window: usize) usize {
    return suffix(raw, window).len();
}

pub fn copy(encoder: anytype, window: usize, output: []u8) error{ OutputTooSmall, InvalidBlockPlan }![]u8 {
    const wrapped = @hasField(@TypeOf(encoder.*), "raw");
    const raw = if (comptime wrapped) &encoder.raw else encoder;
    const history = suffix(raw, window);
    if (output.len < history.len()) return error.OutputTooSmall;
    const destination = output[0..history.len()];
    if (destination.len == 0) return destination;

    try borrows.validate(encoder, &.{}, destination);
    try borrows.validateProfile(encoder, raw.options.compression.memory_profile, &.{}, destination);
    if (comptime wrapped)
        try borrows.validateProfile(encoder, encoder.options.raw.compression.memory_profile, &.{}, destination);
    const allocator = raw.resources.allocator(raw.allocator);
    try borrows.validateProfile(encoder, borrows.inheritedProfile(allocator), &.{}, destination);

    @memcpy(destination[0..history.previous.len], history.previous);
    @memcpy(destination[history.previous.len..], history.buffered);
    return destination;
}
