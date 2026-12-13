const std = @import("std");

pub const Error = error{ SourceReadFailed, TruncatedFrame, IntegerOverflow };

/// Borrowed, stable random-access input. Keep the context, length, and bytes
/// valid for every consumer call. Short callback reads are completed here.
pub const Source = struct {
    context: *anyopaque,
    len: u64,
    read_at: *const fn (context: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize,
    /// Bounds each individual callback destination, including large outputs.
    max_read_size: usize = 64 * 1024,

    /// Return the immutable backing explicitly offered by a ResidentSource.
    /// Other sources retain their ordinary callback contract.
    pub fn residentBacking(self: Source) ?[]const u8 {
        if (self.read_at != ResidentSource.readAt or self.max_read_size == 0) return null;
        const backing: *const ResidentSource = @ptrCast(@alignCast(self.context));
        if (self.len != backing.bytes.len) return null;
        return backing.bytes;
    }

    pub fn allowsBlockReads(self: Source) bool {
        return self.read_at == BlockReadSource.readAt;
    }

    pub fn readExact(self: Source, offset: u64, output: []u8) Error!void {
        if (self.max_read_size == 0) return error.SourceReadFailed;
        const length = std.math.cast(u64, output.len) orelse return error.IntegerOverflow;
        const end = std.math.add(u64, offset, length) catch return error.IntegerOverflow;
        if (end > self.len) return error.TruncatedFrame;
        var position: usize = 0;
        while (position < output.len) {
            const size = @min(self.max_read_size, output.len - position);
            const absolute = std.math.add(u64, offset, position) catch return error.IntegerOverflow;
            const amount = try self.read_at(self.context, absolute, output[position..][0..size]);
            if (amount == 0) return error.TruncatedFrame;
            if (amount > size) return error.SourceReadFailed;
            position += amount;
        }
    }
};

/// Wrap an existing source whose complete contents are already available.
/// Keep this wrapper, its callback context, and its immutable bytes alive
/// for the consumer's lifetime. The bytes must match the callback's
/// address space and remain disjoint from all mutable decode storage.
/// Consumers may use the backing without calling read_at.
pub const ResidentSource = struct {
    input: Source,
    bytes: []const u8,

    pub fn source(self: *ResidentSource) Source {
        return .{
            .context = self,
            .len = self.input.len,
            .read_at = readAt,
            .max_read_size = self.input.max_read_size,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *const ResidentSource = @ptrCast(@alignCast(raw));
        return self.input.read_at(self.input.context, offset, output);
    }
};

/// Allow a block decoder to read a complete admitted payload before parsing
/// it. A callback must honor arbitrary bounded subranges, including reads of
/// bytes a decoder might otherwise skip. A read error can therefore precede
/// a payload format error. This wrapper borrows the underlying source.
pub const BlockReadSource = struct {
    input: Source,

    pub fn source(self: *BlockReadSource) Source {
        return .{
            .context = self,
            .len = self.input.len,
            .read_at = readAt,
            .max_read_size = self.input.max_read_size,
        };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *const BlockReadSource = @ptrCast(@alignCast(raw));
        if (output.len > self.input.max_read_size) return error.SourceReadFailed;
        return self.input.read_at(self.input.context, offset, output);
    }
};

pub const SliceSource = struct {
    bytes: []const u8,

    pub fn source(self: *SliceSource) Source {
        return .{ .context = self, .len = self.bytes.len, .read_at = readAt };
    }

    fn readAt(context: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *SliceSource = @ptrCast(@alignCast(context));
        const start = std.math.cast(usize, offset) orelse return error.SourceReadFailed;
        if (start >= self.bytes.len) return 0;
        const size = @min(output.len, self.bytes.len - start);
        @memcpy(output[0..size], self.bytes[start..][0..size]);
        return size;
    }
};

test "byte source completes short reads and bounds callback requests" {
    const Context = struct {
        bytes: []const u8,
        max_requested: usize = 0,
        fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.max_requested = @max(self.max_requested, output.len);
            const start = std.math.cast(usize, offset) orelse return error.SourceReadFailed;
            if (start >= self.bytes.len) return 0;
            const size = @min(2, @min(output.len, self.bytes.len - start));
            @memcpy(output[0..size], self.bytes[start..][0..size]);
            return size;
        }
    };
    var context = Context{ .bytes = "0123456789abcdef" };
    const input = Source{ .context = &context, .len = context.bytes.len, .read_at = Context.readAt, .max_read_size = 3 };
    var output: [10]u8 = undefined;
    try input.readExact(3, &output);
    try std.testing.expectEqualStrings("3456789abc", &output);
    try std.testing.expectEqual(@as(usize, 3), context.max_requested);
    try std.testing.expectError(error.TruncatedFrame, input.readExact(7, &output));
    try std.testing.expectError(error.IntegerOverflow, input.readExact(std.math.maxInt(u64), output[0..1]));
}

test "byte source distinguishes callback failures truncation and invalid counts" {
    const Context = struct {
        mode: enum { fail, eof, excessive },
        fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
            _ = offset;
            const self: *@This() = @ptrCast(@alignCast(raw));
            return switch (self.mode) {
                .fail => error.SourceReadFailed,
                .eof => 0,
                .excessive => output.len + 1,
            };
        }
    };
    var context = Context{ .mode = .fail };
    var input = Source{ .context = &context, .len = 1, .read_at = Context.readAt };
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.SourceReadFailed, input.readExact(0, &output));
    context.mode = .eof;
    try std.testing.expectError(error.TruncatedFrame, input.readExact(0, &output));
    context.mode = .excessive;
    try std.testing.expectError(error.SourceReadFailed, input.readExact(0, &output));
    input.max_read_size = 0;
    try std.testing.expectError(error.SourceReadFailed, input.readExact(0, &output));
}

test "block read and resident byte sources admit distinct access" {
    var slice: SliceSource = .{ .bytes = "01234567" };
    var input = slice.source();
    input.max_read_size = 2;
    var resident: ResidentSource = .{ .input = input, .bytes = slice.bytes };
    var block: BlockReadSource = .{ .input = input };
    try std.testing.expect(!resident.source().allowsBlockReads());
    try std.testing.expectEqualSlices(u8, slice.bytes, resident.source().residentBacking().?);
    const view = block.source();
    try std.testing.expect(view.allowsBlockReads());
    try std.testing.expect(view.residentBacking() == null);
    var output: [3]u8 = undefined;
    try std.testing.expectError(error.SourceReadFailed, view.read_at(view.context, 0, &output));
    try view.readExact(1, &output);
    try std.testing.expectEqualSlices(u8, "123", &output);
}
