//! Reuse the unread part of a bounded random-access input page.
const core = @import("../core.zig");
const byte_source = @import("source.zig");

pub const Cursor = struct {
    source: byte_source.Source,
    page: []u8,
    offset: u64,
    end: u64,
    read_len: usize = 0,
    used: usize = 0,

    pub const Error = core.Error || byte_source.Error;

    pub fn init(source: byte_source.Source, page: []u8, start: u64, end: u64) Error!Cursor {
        if (start > end or end > source.len) return error.InvalidBlockPlan;
        if (page.len == 0) return error.OutputTooSmall;
        return .{ .source = source, .page = page, .offset = start, .end = end };
    }

    pub fn current(self: *Cursor) Error![]const u8 {
        return self.currentLimited(self.page.len);
    }

    /// Limit a read-ahead request while the caller is validating a header.
    pub fn currentLimited(self: *Cursor, maximum: usize) Error![]const u8 {
        if (maximum == 0) return &.{};
        if (self.used == self.read_len) {
            if (self.offset == self.end) return &.{};
            const len: usize = @intCast(@min(self.page.len, maximum, self.end - self.offset));
            try self.source.readExact(self.offset, self.page[0..len]);
            self.read_len = len;
            self.used = 0;
        }
        const unread = self.page[self.used..self.read_len];
        return unread[0..@min(unread.len, maximum)];
    }

    pub fn advance(self: *Cursor, amount: usize) Error!void {
        if (amount > self.read_len - self.used) return error.InvalidStreamState;
        self.offset += amount;
        self.used += amount;
    }
};
