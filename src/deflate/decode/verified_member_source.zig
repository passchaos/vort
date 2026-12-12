//! Stage one zlib or gzip member until its footer has been checked.
const std = @import("std");
const core = @import("../../core.zig");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const source_decode = @import("../../io/decode_source.zig");
const absolute = source_decode.absolute;
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const Count = core.StreamCount;

pub fn Decoder(comptime MemberSource: type) type {
    const Incremental = @FieldType(MemberSource, "decoder");
    return struct {
        const Self = @This();
        pub const Error = MemberSource.Error;
        pub const Options = MemberSource.Options;
        pub const Result = MemberSource.Result;
        pub const MemberResult = MemberSource.MemberResult;
        pub const MemberCheckpoint = MemberSource.MemberCheckpoint;
        pub const HeaderObserver = MemberSource.HeaderObserver;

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

        decoder: MemberSource,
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
            try requireChecksums(options.decode);
            try validateScratch(member_scratch, history, input_scratch);
            const decoder = try MemberSource.init(options, history, input_scratch);
            return initPublisher(decoder, member_scratch, options.checkpoint);
        }

        /// Adopt a fresh incremental decoder, including any configured zlib dictionaries.
        pub fn initFromDecoder(range: source_decode.RangeOptions, incremental: Incremental, input_scratch: []u8, member_scratch: []u8) Error!Self {
            try requireChecksums(incremental.options);
            const decoder = try MemberSource.initFromDecoder(range, incremental, input_scratch);
            return initPublisher(decoder, member_scratch, null);
        }

        /// Restore counters in the original ranges and adopt a fresh decoder configuration.
        pub fn initFromDecoderAtCheckpoint(range: source_decode.RangeOptions, incremental: Incremental, input_scratch: []u8, member_scratch: []u8, saved: MemberCheckpoint) Error!Self {
            try requireChecksums(incremental.options);
            const decoder = try MemberSource.initFromDecoderAtCheckpoint(range, incremental, input_scratch, saved);
            return initPublisher(decoder, member_scratch, saved);
        }

        fn initPublisher(decoder: MemberSource, member_scratch: []u8, saved: ?MemberCheckpoint) Error!Self {
            const written = if (saved) |checkpoint_value| checkpoint_value.output_written else 0;
            const self: Self = .{
                .decoder = decoder,
                .scratch = member_scratch,
                .committed = saved,
                .complete_output_written = written,
                .output_written = written,
            };
            try self.admitScratch(member_scratch);
            return self;
        }

        fn requireChecksums(options: Incremental.Options) Error!void {
            const ignored = if (@hasField(Incremental.Options, "ignore_zlib_adler"))
                options.ignore_zlib_adler or options.ignore_gzip_crc32 or options.ignore_gzip_isize
            else if (@hasField(Incremental.Options, "ignore_adler"))
                options.ignore_adler
            else
                options.ignore_crc32 or options.ignore_isize;
            if (ignored) return error.InvalidBlockPlan;
        }

        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            return self.decoder.requiredDictionaryId();
        }

        /// Seed the current zlib member. A mismatch keeps the request pending.
        pub fn provideDictionary(self: *Self, dictionary: []const u8) Error!void {
            if (overlaps(std.mem.asBytes(self), dictionary)) return error.InvalidBlockPlan;
            try self.decoder.provideDictionary(dictionary);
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

        pub fn decodeSnapshot(self: *const Self) Incremental.Snapshot {
            return self.decoder.decodeSnapshot();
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
            const history = if (@hasDecl(Incremental, "sourceHistory"))
                self.decoder.decoder.sourceHistory()
            else
                self.decoder.decoder.raw.history;
            const input_scratch = self.decoder.input_scratch;
            if (overlaps(receiver, scratch) or overlaps(receiver, history) or overlaps(receiver, input_scratch))
                return error.InvalidBlockPlan;
            try validateScratch(scratch, history, input_scratch);
            if (@hasDecl(Incremental, "validateSourceBorrows"))
                try self.decoder.decoder.validateSourceBorrows(receiver, scratch);
        }
    };
}

fn validateScratch(scratch: []const u8, history: []const u8, input_scratch: []const u8) core.Error!void {
    if (overlaps(scratch, history) or overlaps(scratch, input_scratch)) return error.InvalidBlockPlan;
}
