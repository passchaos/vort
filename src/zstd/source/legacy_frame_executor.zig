//! Execution of one source-backed frame of an earlier Zstd format.
//!
//! The executor walks the block headers of the frame in the caller's
//! random-access source, reads one block at a time into the caller's staging
//! buffer and hands it to the stream driver of the legacy decoders, which
//! decodes it into a buffer of its own and takes the bytes before a match
//! from the caller's history ring. The driver and its three buffers live in
//! the caller's legacy workspace, so nothing is allocated here.
//!
//! Source backing and every caller workspace must remain alive and
//! immutable for the executor lifetime. A retryable source failure leaves
//! the current block uncommitted; a later `execute` restarts only that
//! block. Other failures poison the executor.

const std = @import("std");
const core = @import("../../core.zig");
const StreamingXxHash64 = @import("../../checksum/xxh64_stream.zig").XxHash64;
const history_workspace = @import("../decode/history_workspace.zig");
const legacy_decoder = @import("../legacy/decoder.zig");
const legacy_stream = @import("../legacy/stream.zig");
const block_limit = @import("../frame/block_limit.zig");
const source_frame = @import("frame.zig");
const source_input = @import("input.zig");

const Count = core.StreamCount;
const count = core.stream_count;

pub const Error = core.Error || source_frame.Error || legacy_stream.Error;

pub const Limits = struct {
    max_block_size: usize = block_limit.maximum,
    /// Whole-frame decoded-byte cap, independent of the declared content size.
    frame_decoded_max: Count = std.math.maxInt(Count),
    /// Read the checksum of a frame of 0.7 without comparing it.
    ignore_checksum: bool = false,
};

pub const Phase = enum {
    next_block,
    drain,
    done,
};

pub const Snapshot = struct {
    phase: Phase,
    frame_decoded: Count,
};

pub const DrainResult = struct {
    written: usize,
    status: Status,

    pub const Status = enum {
        need_output,
        block_drained,
    };
};

/// Bytes the driver of a legacy stream needs beyond the staging buffer:
/// its own state and the output of one block, and the two buffers it
/// decodes a block through.
pub fn workspaceLen() usize {
    return @sizeOf(legacy_stream.Stream) + 3 * legacy_stream.block_size_max;
}

/// The alignment the legacy workspace needs.
pub const workspace_alignment: std.mem.Alignment = .of(legacy_stream.Stream);

fn appendToRing(context: *const anyopaque, bytes: []const u8) legacy_stream.Error!void {
    const ring: *const history_workspace.Binding = @ptrCast(@alignCast(context));
    @constCast(ring).append(bytes);
}

fn copyFromRing(context: *const anyopaque, history: []const u8, output: []u8, written: *usize, block_start: usize, position: Count, distance: usize, length: usize) legacy_decoder.Error!void {
    const ring: *const history_workspace.Binding = @ptrCast(@alignCast(context));
    ring.copyMatch(history, output, written, block_start, position, distance, length) catch |err| {
        return if (err == error.OutputTooSmall) error.OutputTooSmall else error.CorruptFrame;
    };
}

pub const LegacyExecutor = struct {
    const Self = @This();

    frame: source_frame.LegacyFrameLayout,
    driver: *legacy_stream.Stream,
    /// The output of one block and the two buffers the driver decodes a
    /// block through.
    buffers: []u8,
    history: *history_workspace.Binding,
    staging: []u8,
    limits: Limits,
    hasher: StreamingXxHash64 = StreamingXxHash64.init(0),
    phase: Phase = .next_block,
    next_header_offset: u64,
    block_index: Count = 0,
    staged_len: usize = 0,
    drain_offset: usize = 0,
    frame_decoded: Count = 0,
    frame_end_offset: u64 = 0,
    failure: ?Error = null,

    /// Validate the frame header and every caller workspace before the first
    /// source read. `legacy` needs `workspaceLen` bytes and `staging` one
    /// block with its header. The history ring must be started for the
    /// window of the frame and the content of `dictionary`, which is in the
    /// format of the frame or empty.
    pub fn init(
        frame: source_frame.LegacyFrameLayout,
        legacy: []u8,
        history: *history_workspace.Binding,
        staging: []u8,
        dictionary: []const u8,
        limits: Limits,
    ) Error!Self {
        try block_limit.validate(limits.max_block_size);
        if (legacy.len < workspaceLen()) return error.OutputTooSmall;
        if (@intFromPtr(legacy.ptr) % workspace_alignment.toByteUnits() != 0) return error.OutputTooSmall;
        if (staging.len < limits.max_block_size + 3) return error.OutputTooSmall;
        const driver: *legacy_stream.Stream = @ptrCast(@alignCast(legacy[0..@sizeOf(legacy_stream.Stream)]));
        driver.* = legacy_stream.Stream.init(frame.version);
        driver.maxBlockSize(limits.max_block_size);
        if (dictionary.len != 0) try driver.loadDictionary(dictionary);
        try driver.startAfterHeader(frame.header);
        const rest = legacy[@sizeOf(legacy_stream.Stream)..];
        const executor = Self{
            .frame = frame,
            .driver = driver,
            .buffers = rest,
            .history = history,
            .staging = staging,
            .limits = limits,
            .next_header_offset = frame.first_block_offset,
        };
        if (frame.header.content_size) |expected| {
            if (frame.version == .v07 and expected > limits.frame_decoded_max) return error.OutputLimitExceeded;
        }
        return executor;
    }

    /// Read and decode the next block. Its output waits for `drain`.
    pub fn execute(self: *LegacyExecutor) Error!void {
        if (self.failure) |err| return err;
        const block = self.loadBlock() catch |err| {
            if (!source_input.isRetryable(err)) self.failure = err;
            return err;
        };
        self.executeBlock(block) catch |err| {
            self.failure = err;
            return err;
        };
    }

    fn loadBlock(self: *LegacyExecutor) Error!source_frame.LegacyBlockLayout {
        if (self.phase != .next_block) return error.InvalidStreamState;
        const block = try source_frame.parseLegacyBlockWithLimit(self.frame, self.next_header_offset, self.limits.max_block_size);
        const wire_len = 3 + @as(usize, @intCast(block.payload.len));
        try block.header_range.readExact(0, self.staging[0..3]);
        if (block.payload.len != 0) try block.payload.readExact(0, self.staging[3..wire_len]);
        return block;
    }

    fn executeBlock(self: *LegacyExecutor, block: source_frame.LegacyBlockLayout) Error!void {
        const wire_len = 3 + @as(usize, @intCast(block.payload.len));
        self.next_header_offset = block.next_header_offset;

        const history = legacy_stream.History{
            .context = self.history,
            .append = appendToRing,
            .copy = .{ .context = self.history, .copy = copyFromRing },
        };
        const block_size = legacy_stream.block_size_max;
        const block_output = self.buffers[0..block_size];
        const payload = self.buffers[block_size .. 2 * block_size];
        const decoded = self.buffers[2 * block_size .. 3 * block_size];
        var input_pos: usize = 0;
        var finished = false;
        self.staged_len = 0;
        while (input_pos < wire_len) {
            const result = try self.driver.step(
                self.staging[input_pos..wire_len],
                block_output[self.staged_len..],
                payload,
                decoded,
                history,
            );
            input_pos += result.input_read;
            self.staged_len += result.output_written;
            finished = finished or result.finished;
            if (result.input_read == 0 and result.output_written == 0) return error.OutputTooSmall;
        }
        self.drain_offset = 0;
        self.frame_decoded = try count.addLocal(self.frame_decoded, self.staged_len);
        if (self.frame_decoded > self.limits.frame_decoded_max) return error.OutputLimitExceeded;
        self.hasher.update(block_output[0..self.staged_len]);
        if (finished) {
            if (!self.limits.ignore_checksum)
                try self.driver.verifyChecksum(@intCast((self.hasher.final() >> 11) & 0x3F_FFFF));
            self.frame_end_offset = self.next_header_offset;
            self.phase = .done;
        } else {
            self.block_index += 1;
            self.phase = if (self.staged_len == 0) .next_block else .drain;
        }
    }

    /// Hand the output of the current block out.
    pub fn drain(self: *LegacyExecutor, output: []u8) Error!DrainResult {
        if (self.failure) |err| return err;
        if (self.phase != .drain) return error.InvalidStreamState;
        const pending = self.staged_len - self.drain_offset;
        const n = @min(pending, output.len);
        const block_output = self.buffers[0..legacy_stream.block_size_max];
        @memcpy(output[0..n], block_output[self.drain_offset..][0..n]);
        self.drain_offset += n;
        if (self.drain_offset != self.staged_len) return .{ .written = n, .status = .need_output };
        try self.discardCommittedBlock();
        return .{ .written = n, .status = .block_drained };
    }

    /// Borrow the decoded block until it is released.
    pub fn committedBytes(self: *const LegacyExecutor) Error![]const u8 {
        if (self.failure) |err| return err;
        if (self.phase != .drain) return error.InvalidStreamState;
        return self.buffers[0..self.staged_len];
    }

    pub fn discardCommittedBlock(self: *LegacyExecutor) Error!void {
        if (self.failure) |err| return err;
        if (self.phase != .drain) return error.InvalidStreamState;
        self.phase = .next_block;
    }

    /// The seek table stores the low 32 bits of the full decoded XXH64.
    pub fn frameContentChecksum(self: *LegacyExecutor) Error!u32 {
        if (self.phase != .done) return error.InvalidStreamState;
        return @truncate(self.hasher.final());
    }

    /// Source offset of the byte after the end mark.
    pub fn frameEndOffset(self: *const LegacyExecutor) Error!u64 {
        if (self.phase != .done) return error.InvalidStreamState;
        return self.frame_end_offset;
    }

    pub fn snapshot(self: *const LegacyExecutor) Snapshot {
        return .{ .phase = self.phase, .frame_decoded = self.frame_decoded };
    }
};
