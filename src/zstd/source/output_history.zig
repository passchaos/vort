//! Retained output for dictionary-free Source frames that outgrow a window.
//! A block may write only into a full reservation outside the live window.
//! At a wrap, the previous run's end stays available as external history
//! until the new prefix itself contains a full window.
const std = @import("std");
const core = @import("../../core.zig");
const match_copy = @import("../sequence/match_copy.zig");

pub const Mode = enum { staging, linear, wrapping };

pub fn BlockFor(comptime mode: Mode) type {
    return if (mode == .wrapping) Block else void;
}

pub const Arena = struct {
    capacity: usize = 0,
    end: usize = 0,
    previous_end: usize = 0,

    pub fn init(storage_len: usize, window: usize, block_max: usize) Arena {
        if (block_max == 0 or storage_len < window or
            (storage_len - window) / 2 < block_max)
            return .{};
        return .{ .capacity = window + 2 * block_max };
    }

    pub fn reserve(self: Arena, storage: []u8, block_max: usize) Block {
        const bytes = storage[0..self.capacity];
        if (bytes.len - self.end < block_max) {
            // The previous run ended above window + block_max, so a full
            // block at zero cannot overwrite the previous visible suffix.
            return .{ .bytes = bytes, .start = 0, .previous_end = self.end };
        }
        return .{ .bytes = bytes, .start = self.end, .previous_end = self.previous_end };
    }

    pub fn commit(self: *Arena, block: Block, len: usize) void {
        self.end = block.start + len;
        self.previous_end = block.previous_end;
    }
};

pub const Block = struct {
    bytes: []u8,
    start: usize,
    previous_end: usize,

    pub fn destination(self: Block, block_max: usize) []u8 {
        return self.bytes[self.start..][0..block_max];
    }

    pub fn validate(
        self: Block,
        storage: []u8,
        window: usize,
        block_max: usize,
        produced: core.StreamCount,
    ) core.Error!void {
        const count = core.stream_count;
        if (self.bytes.ptr != storage.ptr or self.bytes.len > storage.len or
            self.start > self.bytes.len or block_max > self.bytes.len - self.start or
            self.previous_end > self.bytes.len or count.fromLocal(self.start) > produced)
            return error.InvalidBlockPlan;
        const prefix = count.fromLocal(self.start);
        if (self.previous_end == 0) {
            if (produced != prefix) return error.InvalidBlockPlan;
        } else {
            if (count.fromLocal(self.previous_end) > produced - prefix or self.previous_end < window or
                self.previous_end - window < block_max)
                return error.InvalidBlockPlan;
        }
    }

    pub fn copyMatch(self: Block, window: usize, written: *usize, distance: usize, len: usize) core.Error!void {
        if (distance == 0 or distance > window) return error.InvalidMatch;
        var cursor = self.start + written.*;
        if (distance <= cursor) {
            match_copy.append(self.bytes, &cursor, cursor - distance, len);
        } else {
            if (self.previous_end == 0) return error.InvalidMatch;
            const back = distance - cursor;
            const seed = @min(len, back);
            @memcpy(self.bytes[cursor..][0..seed], self.bytes[self.previous_end - back ..][0..seed]);
            cursor += seed;
            if (seed < len) match_copy.append(self.bytes, &cursor, 0, len - seed);
        }
        written.* = cursor - self.start;
    }
};
