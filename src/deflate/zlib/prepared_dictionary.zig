const std = @import("std");
const Adler32 = @import("../../checksum.zig").Adler32;
const overlaps = @import("../decoder/output_alias.zig").overlaps;

/// A complete RFC 1950 DICTID and the immutable history suffix needed by
/// Deflate. Construct via init or Builder.finish so the two describe the same
/// dictionary. The discarded prefix is never borrowed by a decoder.
pub const PreparedDictionary = struct {
    id: u32,
    history: []const u8,

    pub const window_len = @import("../../lz77.zig").default_window_len;

    pub fn init(bytes: []const u8) PreparedDictionary {
        return .{ .id = Adler32.hash(bytes), .history = bytes[bytes.len -| window_len..] };
    }

    /// Caller-owned storage for a dictionary supplied in chunks. Input may
    /// be released after update. finish borrows storage in this builder:
    /// keep it at a stable address and immutable while using the result.
    pub const Builder = struct {
        ring: [window_len]u8 = undefined,
        len: usize = 0,
        next: usize = 0,
        adler: Adler32 = Adler32.init(),

        pub fn update(self: *Builder, input: []const u8) error{InvalidBlockPlan}!void {
            if (input.len == 0) return;
            if (overlaps(std.mem.asBytes(self), input)) return error.InvalidBlockPlan;
            self.adler.update(input);
            if (input.len >= window_len) {
                @memcpy(&self.ring, input[input.len - window_len ..]);
                self.len = window_len;
                self.next = 0;
                return;
            }
            const first = @min(input.len, window_len - self.next);
            @memcpy(self.ring[self.next..][0..first], input[0..first]);
            @memcpy(self.ring[0 .. input.len - first], input[first..]);
            self.next = (self.next + input.len) % window_len;
            self.len = @min(self.len + input.len, window_len);
        }

        pub fn finish(self: *Builder) PreparedDictionary {
            if (self.len == window_len and self.next != 0) {
                std.mem.rotate(u8, &self.ring, self.next);
                self.next = 0;
            }
            return .{ .id = self.adler.digest(), .history = self.ring[0..self.len] };
        }
    };
};
