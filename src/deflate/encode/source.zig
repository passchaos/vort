//! Drive Raw Deflate, zlib, and gzip encoding through retryable byte callbacks.
const std = @import("std");
const core = @import("../../core.zig");
const count = core.stream_count;
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const transport = @import("../../io/encode_source.zig");
const borrows = @import("../incremental/encoder/step_borrows.zig");
const overlaps = @import("../decoder/output_alias.zig").overlaps;

pub fn Encoder(comptime Incremental: type) type {
    const wrapped = @hasField(Incremental, "raw");
    const gzip = @hasDecl(Incremental, "nextMemberWithOptions");
    const Raw = if (wrapped) @FieldType(Incremental, "raw") else Incremental;
    const ParameterSet = @typeInfo(@FieldType(Incremental.Snapshot, "active_params")).optional.child;
    return struct {
        const Self = @This();
        pub const Error = Incremental.Error || byte_source.Error || byte_sink.Error || error{InvalidStreamState};
        pub const Params = ParameterSet;
        pub const ParamsError = Error || Incremental.ParamsError;
        pub const InputRange = transport.InputRange;
        pub const FlushMode = enum { block, partial, sync, full };
        pub const Options = struct {
            encode: Incremental.Options = .{},
            expected_input_len: ?u64 = null,
            dictionary: []const u8 = &.{},
            output_offset: u64 = 0,
            max_output_len: u64 = std.math.maxInt(u64),
        };
        pub const Snapshot = struct {
            input_read: u64,
            stream_input: u64,
            encoded_output: u64,
            output_written: u64,
            buffered_input: usize,
            pending_output: usize,
            stream_count: u64,
            done: bool,
            active_params: ?Params = null,
            pending_params: ?Params = null,
        };
        pub const Result = struct {
            input_read: u64,
            output_written: u64,
            next_output_offset: u64,
            stream_count: u64,
        };

        const ParamsChange = struct { requested: Params, previous: ?Params };
        const State = union(enum) {
            ready,
            input: transport.Input,
            flushing: FlushMode,
            changing_params: ParamsChange,
            finishing,
            done,
        };

        encoder: Incremental,
        scratch: []u8,
        output_offset: u64,
        max_output_len: u64,
        state: State = .ready,
        input_start: usize = 0,
        input_end: usize = 0,
        pending: []const u8 = &.{},
        input_read: u64 = 0,
        encoded_output: u64 = 0,
        output_written: u64 = 0,
        stream_count: u64 = 0,

        pub fn init(allocator: std.mem.Allocator, options: Options, input_scratch: []u8) Error!Self {
            if (input_scratch.len == 0) return error.OutputTooSmall;
            if (gzip and options.dictionary.len != 0) return error.InvalidBlockPlan;
            try validateOptions(options.encode, options.expected_input_len);
            const self: Self = .{
                .encoder = if (gzip)
                    if (options.expected_input_len) |size|
                        Incremental.initExactSize(allocator, options.encode, size)
                    else
                        Incremental.initWithOptions(allocator, options.encode)
                else if (options.expected_input_len) |size|
                    Incremental.initExactSizeWithDictionary(allocator, options.encode, size, options.dictionary)
                else
                    Incremental.initWithDictionary(allocator, options.encode, options.dictionary),
                .scratch = input_scratch,
                .output_offset = options.output_offset,
                .max_output_len = options.max_output_len,
            };
            try self.validateScratch();
            return self;
        }

        pub fn deinit(self: *Self) void {
            self.encoder.deinit();
            self.* = undefined;
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return .{
                .input_read = self.input_read,
                .stream_input = self.encoder.total_input,
                .encoded_output = self.encoded_output,
                .output_written = self.output_written,
                .buffered_input = self.input_end - self.input_start,
                .pending_output = self.pending.len +| self.encoder.pendingOutputLen(),
                .stream_count = self.stream_count,
                .done = self.state == .done,
                .active_params = if (self.state == .changing_params) self.state.changing_params.previous else self.encoder.snapshot().active_params,
                .pending_params = if (self.state == .changing_params) self.state.changing_params.requested else null,
            };
        }

        /// Length of the match-window suffix through input accepted by the
        /// encoder. Bytes read ahead into source scratch are excluded.
        pub fn retainedHistoryLen(self: *const Self) usize {
            return self.encoder.retainedHistoryLen();
        }

        /// Copy the same history as the incremental encoder exposes, also
        /// protecting the callback adapter and its input scratch.
        pub fn copyHistory(self: *const Self, output: []u8) Error![]u8 {
            const len = self.retainedHistoryLen();
            if (output.len < len) return error.OutputTooSmall;
            const destination = output[0..len];
            if (overlaps(destination, std.mem.asBytes(self)) or overlaps(destination, self.scratch))
                return error.InvalidBlockPlan;
            return self.encoder.copyHistory(destination);
        }

        /// Append out-of-band history at a delivered Raw Deflate block boundary.
        /// Finish the previous flush, including all short sink writes, first.
        pub fn appendDictionary(self: *Self, dictionary: []const u8) (Error || error{InvalidEncoderState})!void {
            if (comptime wrapped) return error.InvalidStreamState;
            if (dictionary.len == 0) return;
            if (self.state != .ready or self.pending.len != 0) return error.InvalidStreamState;
            if (overlaps(std.mem.asBytes(self), dictionary)) return error.InvalidBlockPlan;
            try self.validateScratch();
            try self.encoder.appendDictionary(dictionary);
        }

        /// Feed a source range into the open stream. Retry a callback error
        /// with the same source and range, retaining both scratch and sink.
        pub fn writeSource(self: *Self, source: byte_source.Source, range: InputRange, sink: byte_sink.Sink) Error!void {
            if (self.state != .ready and self.state != .input) return error.InvalidStreamState;
            const input = try transport.Input.init(source, range);
            try self.admit(sink);
            if (self.state == .ready) {
                const size = input.end - input.start;
                const offered = try count.add(self.encoder.total_input, size);
                if (offered > self.raw().options.max_input_len) return error.OutputLimitExceeded;
                if (self.raw().expected_input_len) |expected|
                    if (offered > expected) return error.SizeMismatch;
                _ = try count.add(self.input_read, size);
                self.state = .{ .input = input };
            } else if (!self.state.input.matches(input)) return error.InvalidStreamState;

            while (true) {
                try self.publish(sink);
                const active = &self.state.input;
                if (self.input_start == self.input_end and active.next != active.end) {
                    self.input_end = try active.read(source, self.scratch);
                    self.input_start = 0;
                }
                const bytes = self.scratch[self.input_start..self.input_end];
                switch (self.encoder.stepDetailed(bytes, &.{})) {
                    .failure => |failure| {
                        self.consumeInput(failure.progress.input_read);
                        return failure.err;
                    },
                    .result => |stepped| {
                        self.consumeInput(stepped.progress.input_read);
                        if (stepped.status == .need_input and self.input_start == self.input_end) {
                            if (active.next == active.end) break;
                            continue;
                        }
                        if (stepped.status != .need_output or self.encoder.pendingOutputLen() == 0)
                            return error.InvalidStreamState;
                    },
                }
            }
            self.state = .ready;
        }

        pub fn flush(self: *Self, sink: byte_sink.Sink) Error!void {
            try self.flushWithMode(.sync, sink);
        }

        pub fn fullFlush(self: *Self, sink: byte_sink.Sink) Error!void {
            try self.flushWithMode(.full, sink);
        }

        pub fn flushWithMode(self: *Self, mode: FlushMode, sink: byte_sink.Sink) Error!void {
            switch (self.state) {
                .ready => {},
                .flushing => |active| if (active != mode) return error.InvalidStreamState,
                else => return error.InvalidStreamState,
            }
            try self.admit(sink);
            if (self.state == .ready) {
                switch (mode) {
                    .block => self.encoder.blockFlush(),
                    .partial => self.encoder.partialFlush(),
                    .sync => self.encoder.flush(),
                    .full => self.encoder.fullFlush(),
                }
                self.state = .{ .flushing = mode };
            }
            try self.driveControl(sink);
            self.state = .ready;
        }

        /// Select parameters for subsequent input. When the encoder ends an
        /// old-parameter block, complete its delivery before accepting more
        /// input. Retry a failed delivery with the same parameter values.
        pub fn setParams(self: *Self, params: Params, sink: byte_sink.Sink) ParamsError!void {
            switch (self.state) {
                .ready => {},
                .changing_params => |change| if (!std.meta.eql(change.requested, params)) return error.InvalidStreamState,
                else => return error.InvalidStreamState,
            }
            try self.admit(sink);
            if (self.state == .ready) {
                const previous = self.encoder.snapshot().active_params;
                try self.encoder.requestParams(params);
                if (!self.encoder.snapshot().params_boundary_pending) return;
                self.state = .{ .changing_params = .{ .requested = params, .previous = previous } };
            }
            try self.driveControl(sink);
            self.state = .ready;
        }

        /// Finish the stream or member. Sink length remains caller-controlled.
        pub fn finish(self: *Self, sink: byte_sink.Sink) Error!Result {
            if (self.state != .done) {
                if (self.state != .ready and self.state != .finishing) return error.InvalidStreamState;
                try self.admit(sink);
                const completed = try count.addLocal(self.stream_count, 1);
                if (self.state == .ready) {
                    if (self.raw().expected_input_len) |expected|
                        if (self.encoder.total_input != expected) return error.SizeMismatch;
                    self.encoder.finish();
                    self.state = .finishing;
                }
                try self.driveControl(sink);
                self.stream_count = completed;
                self.state = .done;
            }
            return .{
                .input_read = self.input_read,
                .output_written = self.output_written,
                .next_output_offset = try count.add(self.output_offset, self.output_written),
                .stream_count = self.stream_count,
            };
        }

        /// Retain allocations for another independent stream or gzip member.
        pub fn nextStream(self: *Self, options: Incremental.Options, expected_input_len: ?u64, dictionary: []const u8) Error!void {
            if (self.state != .done) return error.InvalidStreamState;
            if (gzip and dictionary.len != 0) return error.InvalidBlockPlan;
            const receiver = std.mem.asBytes(self);
            if (overlaps(receiver, self.scratch) or overlaps(receiver, dictionary) or overlaps(self.scratch, dictionary))
                return error.InvalidBlockPlan;
            const profile = rawOptions(options).compression.memory_profile;
            if (profile) |value| {
                const bytes = std.mem.asBytes(value);
                if (overlaps(receiver, bytes) or overlaps(self.scratch, bytes)) return error.InvalidBlockPlan;
            }
            if (gzip) {
                inline for (.{ "extra", "filename", "comment" }) |field| {
                    if (@field(options.header, field)) |bytes|
                        if (overlaps(receiver, bytes) or overlaps(self.scratch, bytes)) return error.InvalidBlockPlan;
                }
                if (expected_input_len) |size| {
                    try self.encoder.nextMemberExactSizeWithOptions(options, size);
                } else try self.encoder.nextMemberWithOptions(options);
            } else if (wrapped) {
                if (expected_input_len) |size| {
                    try self.encoder.nextStreamExactSize(options, dictionary, size);
                } else try self.encoder.nextStream(options, dictionary);
            } else {
                try validateOptions(options, expected_input_len);
                try borrows.validateDictionaryTransition(&self.encoder, dictionary);
                if (profile) |value| try borrows.validateDictionaryTransition(&self.encoder, std.mem.asBytes(value));
                try borrows.validateProfileDictionary(profile, dictionary);
                try borrows.validateProfileDictionary(borrows.inheritedProfile(self.encoder.allocator), dictionary);
                self.encoder.expected_input_len = expected_input_len;
                self.encoder.dictionary = dictionary;
                self.encoder.resetWithOptions(options);
            }
            // The lower-level wrapper resets can carry an existing pledge.
            // The source API takes the pledge for each new stream explicitly.
            if (wrapped) self.encoder.raw.expected_input_len = expected_input_len;
            self.state = .ready;
        }

        /// Start a Raw Deflate continuation with the retained match window.
        /// The previous stream must have been fully delivered to the sink.
        pub fn nextStreamKeepHistory(self: *Self, options: Incremental.Options, expected_input_len: ?u64) Error!void {
            if (comptime wrapped) return error.InvalidStreamState;
            if (self.state != .done) return error.InvalidStreamState;
            try validateOptions(options, expected_input_len);
            try self.validateScratch();
            const profile = options.compression.memory_profile;
            if (profile) |value| {
                if (overlaps(std.mem.asBytes(self), std.mem.asBytes(value))) return error.InvalidBlockPlan;
                try borrows.validateProfile(&self.encoder, value, &.{}, self.scratch);
            }
            self.encoder.resetKeepHistoryWithOptions(options, expected_input_len);
            self.state = .ready;
        }

        fn driveControl(self: *Self, sink: byte_sink.Sink) Error!void {
            while (true) {
                try self.publish(sink);
                switch ((try self.encoder.step(&.{}, &.{})).status) {
                    .need_input => if (self.state == .flushing or self.state == .changing_params) return else return error.InvalidStreamState,
                    .done => if (self.state == .finishing) return else return error.InvalidStreamState,
                    .need_output => if (self.encoder.pendingOutputLen() == 0) return error.InvalidStreamState,
                }
            }
        }

        fn consumeInput(self: *Self, n: usize) void {
            self.input_start += n;
            self.input_read += n;
        }

        fn publish(self: *Self, sink: byte_sink.Sink) Error!void {
            while (true) {
                try transport.drain(sink, self.output_offset, self.max_output_len, &self.output_written, &self.pending);
                const available = self.encoder.pendingOutputLen();
                if (available == 0) return;
                _ = try count.addLocal(self.encoded_output, available);
                self.pending = try self.encoder.takeOutput(0);
                if (self.pending.len == 0) return error.InvalidStreamState;
                self.encoded_output += self.pending.len;
            }
        }

        fn raw(self: *const Self) *const Raw {
            return if (wrapped) &self.encoder.raw else &self.encoder;
        }

        fn rawOptions(options: Incremental.Options) Raw.Options {
            return if (wrapped) options.raw else options;
        }

        fn validateOptions(options: Incremental.Options, expected: ?u64) Error!void {
            if (expected) |size| {
                try Raw.validateExactSizeOptions(rawOptions(options), size);
            } else try Raw.validateOptions(rawOptions(options));
        }

        fn validateScratch(self: *const Self) Error!void {
            if (overlaps(std.mem.asBytes(self), self.scratch)) return error.InvalidBlockPlan;
            // Callbacks write scratch before the incremental encoder reads it.
            try borrows.validate(&self.encoder, &.{}, self.scratch);
            try borrows.validateProfile(&self.encoder, self.raw().options.compression.memory_profile, &.{}, self.scratch);
            if (wrapped) try borrows.validateProfile(&self.encoder, self.encoder.options.raw.compression.memory_profile, &.{}, self.scratch);
            const allocator = self.raw().resources.allocator(self.raw().allocator);
            try borrows.validateProfile(&self.encoder, borrows.inheritedProfile(allocator), &.{}, self.scratch);
        }

        fn admit(self: *const Self, sink: byte_sink.Sink) Error!void {
            try self.validateScratch();
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
        }
    };
}
