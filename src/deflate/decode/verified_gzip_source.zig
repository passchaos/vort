//! Stage one gzip member until its footer has been checked.
const std = @import("std");
const core = @import("../../core.zig");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const absolute = @import("../../io/decode_source.zig").absolute;
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const Count = core.StreamCount;

pub fn Decoder(comptime GzipSource: type) type {
    return struct {
        const Self = @This();
        pub const Error = GzipSource.Error;
        pub const Options = GzipSource.Options;
        pub const Result = GzipSource.Result;
        pub const MemberResult = GzipSource.MemberResult;
        pub const MemberCheckpoint = GzipSource.MemberCheckpoint;
        pub const HeaderObserver = GzipSource.HeaderObserver;

        pub const Snapshot = struct {
            input_read: Count,
            decoded_output: Count,
            /// Plaintext acknowledged by the caller's sink.
            output_written: Count,
            /// Acknowledged output through the last complete member.
            complete_output_written: Count,
            staged_output: usize,
            /// Verified bytes remaining in the current publication.
            pending_output: usize,
            /// Lower bound for accepting the next decoded span after exhaustion.
            required_member_scratch_len: ?Count,
            done: bool,
        };

        const State = union(enum) {
            decoding,
            publishing: MemberResult,
            done: Result,
        };

        decoder: GzipSource,
        scratch: []u8,
        staged: usize = 0,
        published: usize = 0,
        required_scratch_len: ?Count = null,
        committed: ?MemberCheckpoint,
        complete_output_written: Count,
        output_written: Count,
        state: State = .decoding,

        /// Caller storage must be disjoint and remain live through retries.
        pub fn init(options: Options, history: []u8, input_scratch: []u8, member_scratch: []u8) Error!Self {
            if (options.decode.ignore_crc32 or options.decode.ignore_isize) return error.InvalidBlockPlan;
            try validateScratch(member_scratch, history, input_scratch);
            const decoder = try GzipSource.init(options, history, input_scratch);
            const written = if (options.checkpoint) |saved| saved.output_written else 0;
            return .{
                .decoder = decoder,
                .scratch = member_scratch,
                .committed = options.checkpoint,
                .complete_output_written = written,
                .output_written = written,
            };
        }

        /// Preserve the staged plaintext when growing or moving scratch.
        pub fn replaceMemberScratch(self: *Self, scratch: []u8) Error!void {
            if (self.state != .decoding) return error.InvalidStreamState;
            if (self.decoder.transport.failure) |err| return err;
            try self.admitScratch(scratch);
            if (scratch.len < self.staged) return error.OutputTooSmall;
            @memmove(scratch[0..self.staged], self.scratch[0..self.staged]);
            self.scratch = scratch;
            if (self.required_scratch_len) |needed| {
                if (needed <= scratch.len) self.required_scratch_len = null;
            }
        }

        /// Trusted restart point in the same ranges and destination mapping.
        pub fn checkpoint(self: *const Self) ?MemberCheckpoint {
            return self.committed;
        }

        pub fn snapshot(self: *const Self) Snapshot {
            const decoded = self.decoder.snapshot();
            return .{
                .input_read = decoded.input_read,
                .decoded_output = decoded.decoded_output,
                .output_written = self.output_written,
                .complete_output_written = self.complete_output_written,
                .staged_output = self.staged,
                .pending_output = if (self.state == .publishing) self.staged - self.published else 0,
                .required_member_scratch_len = self.required_scratch_len,
                .done = self.state == .done,
            };
        }

        pub fn pump(self: *Self, source: Source, sink: Sink) Error!Result {
            return self.pumpWithHeaderEvents(source, sink, null);
        }

        /// Header events are reported as the input is accepted. Plaintext
        /// becomes available to the sink after the corresponding footer.
        pub fn pumpWithHeaderEvents(self: *Self, source: Source, sink: Sink, observer: ?HeaderObserver) Error!Result {
            while (true) {
                switch (try self.pumpToMemberBoundary(source, sink, observer)) {
                    .member_boundary => {},
                    .done => |result| return result,
                }
            }
        }

        /// Decode and deliver one complete member in concatenated mode.
        /// Retain an interrupted publication and drain it before more input.
        pub fn pumpToMemberBoundary(self: *Self, source: Source, sink: Sink, observer: ?HeaderObserver) Error!MemberResult {
            if (self.state == .done) return .{ .done = self.state.done };
            try self.admitScratch(self.scratch);
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
            if (self.state == .decoding) {
                self.required_scratch_len = null;
                const result = self.decoder.pumpToMemberBoundary(source, .{
                    .context = self,
                    .write_at = stageAt,
                    .set_len = rejectStagingResize,
                }, observer) catch |err| {
                    if (err == error.SinkWriteFailed and self.required_scratch_len != null) return error.OutputTooSmall;
                    return err;
                };
                self.state = .{ .publishing = result };
            }

            try self.publish(sink);
            const result = self.state.publishing;
            self.complete_output_written = self.output_written;
            self.staged = 0;
            self.published = 0;
            switch (result) {
                .member_boundary => |saved| {
                    std.debug.assert(saved.output_written == self.output_written);
                    self.committed = saved;
                    self.state = .decoding;
                },
                .done => |done| {
                    std.debug.assert(done.output_written == self.output_written);
                    self.state = .{ .done = done };
                },
            }
            return result;
        }

        fn publish(self: *Self, sink: Sink) Error!void {
            while (self.published < self.staged) {
                const offset = try absolute(self.decoder.range.output_offset, self.output_written);
                const bytes = self.scratch[self.published..self.staged];
                const span = bytes[0..@min(bytes.len, sink.max_write_size)];
                const written = try sink.write_at(sink.context, offset, span);
                if (written == 0 or written > span.len) return error.SinkWriteFailed;
                self.published += written;
                self.output_written += written;
            }
        }

        fn stageAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
            const self: *Self = @ptrCast(@alignCast(raw));
            std.debug.assert(offset - self.decoder.range.output_offset == self.complete_output_written + self.staged);
            if (bytes.len > self.scratch.len - self.staged) {
                self.required_scratch_len = @as(Count, self.staged) + bytes.len;
                return error.SinkWriteFailed;
            }
            @memcpy(self.scratch[self.staged..][0..bytes.len], bytes);
            self.staged += bytes.len;
            return bytes.len;
        }

        fn rejectStagingResize(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
            return error.SinkWriteFailed;
        }

        fn admitScratch(self: *const Self, scratch: []u8) Error!void {
            const receiver = std.mem.asBytes(self);
            const history = self.decoder.decoder.raw.history;
            const input_scratch = self.decoder.input_scratch;
            if (overlaps(receiver, scratch) or overlaps(receiver, history) or overlaps(receiver, input_scratch))
                return error.InvalidBlockPlan;
            try validateScratch(scratch, history, input_scratch);
        }
    };
}

fn validateScratch(scratch: []const u8, history: []const u8, input_scratch: []const u8) core.Error!void {
    if (overlaps(scratch, history) or overlaps(scratch, input_scratch)) return error.InvalidBlockPlan;
}
