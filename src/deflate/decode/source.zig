//! Resumable Inflate over caller-owned source, sink and history storage.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const header_events = @import("../incremental/decoder/gzip_header_events.zig");
const GzipMemberCheckpoint = @import("../incremental/decoder/gzip.zig").MemberCheckpoint;
const Count = core.StreamCount;
const source_decode = @import("../../io/decode_source.zig");
const absolute = source_decode.absolute;
const rangeOptions = source_decode.rangeOptions;

pub const RangeOptions = source_decode.RangeOptions;

const SourceOptions = struct {
    input_offset: u64 = 0,
    /// Available source span beginning at input_offset. Null uses the source end.
    input_len: ?u64 = null,
    output_offset: u64 = 0,
    max_output_len: Count = std.math.maxInt(Count),
    expected_output_len: ?Count = null,
    /// Additional match-distance restriction within the physical format window.
    max_distance: ?usize = null,
};

pub fn Decoder(comptime Raw: type) type {
    return struct {
        const Self = @This();
        pub const Error = Raw.Error || byte_source.Error || byte_sink.Error;
        pub const Options = SourceOptions;
        pub const Result = source_decode.Result;
        pub const Snapshot = source_decode.Snapshot;

        options: Options,
        raw: Raw,
        input_scratch: []u8,
        transport: source_decode.Transport(Driver(Raw, false)) = .{},

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            return initWithDictionary(options, history, input_scratch, "");
        }

        pub fn initWithDictionary(options: Options, history: []u8, input_scratch: []u8, dictionary: []const u8) Error!Self {
            if (history.len < Raw.required_history_len) return error.OutputTooSmall;
            try validateStorage(rangeOptions(options), history, input_scratch, options.expected_output_len, options.max_output_len);
            const raw = try Raw.initWithDictionary(try rawOptions(options), history, dictionary);
            return .{ .options = options, .raw = raw, .input_scratch = input_scratch };
        }

        fn rawOptions(options: Options) Error!Raw.Options {
            const max_distance = options.max_distance orelse Raw.required_history_len;
            if (max_distance > Raw.required_history_len) return error.InvalidBlockPlan;
            return .{
                .allow_trailing_data = true,
                .max_output_len = options.max_output_len,
                .expected_output_len = options.expected_output_len,
                .max_distance = max_distance,
            };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return self.transport.snapshot(&self.raw);
        }

        /// Decode a single raw stream. Retry source or sink failures with the
        /// same stable input and destination offsets. The returned offsets
        /// delimit the stream and its delivered output for the caller.
        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            return self.transport.pump(&self.raw, std.mem.asBytes(self), rangeOptions(self.options), self.input_scratch, true, source, sink, {});
        }

        /// Keep the delivered sliding window and start a new source range.
        /// Use the preceding result's offsets when streams are adjacent.
        pub fn nextStreamKeepHistory(self: *Self, options: Options) Error!void {
            if (self.transport.completed == null) return error.InvalidStreamState;
            try validateStorage(rangeOptions(options), self.raw.history, self.input_scratch, options.expected_output_len, options.max_output_len);
            try Driver(Raw, false).admit(&self.raw, std.mem.asBytes(self), self.input_scratch);
            self.raw.resetKeepHistoryWithOptions(try rawOptions(options));
            self.options = options;
            self.transport = .{};
        }
    };
}

pub fn WrappedDecoder(comptime Wrapped: type) type {
    const SourceDriver = Driver(Wrapped, true);
    const WrappedOptions = struct {
        input_offset: u64 = 0,
        input_len: ?u64 = null,
        output_offset: u64 = 0,
        decode: Wrapped.Options = .{ .allow_trailing_data = true },
        /// Trusted gzip boundary in this same source and destination range.
        checkpoint: ?GzipMemberCheckpoint = null,
    };
    return struct {
        const Self = @This();
        pub const Error = Wrapped.Error || byte_source.Error || byte_sink.Error;
        pub const Options = WrappedOptions;
        pub const Result = source_decode.Result;
        pub const Snapshot = source_decode.Snapshot;
        pub const HeaderObserver = header_events.Observer;
        pub const MemberCheckpoint = GzipMemberCheckpoint;
        pub const MemberResult = union(enum) { member_boundary: MemberCheckpoint, done: Result };

        decoder: Wrapped,
        range: RangeOptions,
        input_scratch: []u8,
        transport: source_decode.Transport(SourceDriver) = .{},

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            const decoder = try Wrapped.init(options.decode, history);
            var self = try initFromDecoder(rangeOptions(options), decoder, input_scratch);
            if (options.checkpoint) |checkpoint| {
                if (comptime !@hasDecl(Wrapped, "restoreGzipMemberCheckpoint")) return error.InvalidStreamState;
                try self.decoder.restoreGzipMemberCheckpoint(checkpoint);
                if (self.range.input_len) |len| {
                    if (checkpoint.input_read > len) return error.TruncatedFrame;
                }
                _ = try absolute(self.range.input_offset, checkpoint.input_read);
                _ = try absolute(self.range.output_offset, checkpoint.output_written);
                self.transport.written = checkpoint.output_written;
            }
            return self;
        }

        /// Adopt a fresh wrapper, including its borrowed dictionary settings.
        pub fn initFromDecoder(options: RangeOptions, decoder: Wrapped, input_scratch: []u8) Error!Self {
            if (!SourceDriver.isFresh(&decoder)) return error.InvalidStreamState;
            const history = SourceDriver.history(&decoder);
            if (history.len == 0) return error.OutputTooSmall;
            try validateStorage(options, history, input_scratch, decoder.options.expected_output_len, decoder.options.max_output_len);
            if (@hasDecl(Wrapped, "validateSourceBorrows")) try decoder.validateSourceBorrows("", input_scratch);
            return .{ .decoder = decoder, .range = options, .input_scratch = input_scratch };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return self.transport.snapshot(&self.decoder);
        }

        pub fn decodeSnapshot(self: *const Self) Wrapped.Snapshot {
            return self.decoder.snapshot();
        }

        pub fn requiredDictionaryId(self: *const Self) ?u32 {
            if (self.transport.failure != null) return null;
            return if (@hasDecl(Wrapped, "requiredDictionaryId")) self.decoder.requiredDictionaryId() else null;
        }

        /// Resolve a pending zlib dictionary request. A mismatched dictionary
        /// leaves that request pending and preserves the buffered input.
        pub fn provideDictionary(self: *Self, dictionary: []const u8) Error!void {
            if (comptime !@hasDecl(Wrapped, "provideDictionary")) return error.InvalidStreamState;
            if (self.transport.failure) |err| return err;
            if (overlaps(std.mem.asBytes(self), dictionary)) return error.InvalidBlockPlan;
            try self.decoder.provideDictionary(dictionary);
        }

        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            return self.transport.pump(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.decoder.options.allow_trailing_data, source, sink, {});
        }

        /// Observe gzip headers as this call accepts their compressed bytes.
        /// Offsets start at the configured input range. Borrowed field bytes
        /// are valid during the event callback. The observer is per-call.
        pub fn pumpWithHeaderEvents(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: HeaderObserver) Error!Result {
            return self.transport.pump(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.decoder.options.allow_trailing_data, source, sink, observer);
        }

        /// Available at a gzip member boundary with its plaintext delivered.
        pub fn memberCheckpoint(self: *const Self) ?MemberCheckpoint {
            if (comptime !@hasDecl(Wrapped, "sourceGzipMemberCheckpoint")) return null;
            if (self.transport.failure != null or self.transport.pending.len != 0) return null;
            const checkpoint = self.decoder.sourceGzipMemberCheckpoint() orelse return null;
            if (self.transport.written != checkpoint.output_written) return null;
            return checkpoint;
        }

        /// Pause after the next footer in concatenated gzip, once that member's
        /// plaintext is delivered. Prefetched input stays buffered. Other
        /// detected streams return the normal final result.
        pub fn pumpToMemberBoundary(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: ?HeaderObserver) Error!MemberResult {
            if (comptime !@hasDecl(Wrapped, "stepBorrowedToMemberBoundary")) return error.InvalidStreamState;
            if (try self.transport.pumpUntil(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.decoder.options.allow_trailing_data, source, sink, MemberStep{ .observer = observer }, SourceDriver.reachedMemberBoundary)) |done|
                return .{ .done = done };
            return .{ .member_boundary = self.memberCheckpoint() orelse unreachable };
        }
    };
}

const MemberStep = struct { observer: ?header_events.Observer };

fn Driver(comptime Codec: type, comptime wrapped: bool) type {
    return struct {
        pub const Decoder = Codec;

        fn isFresh(decoder: *const Codec) bool {
            if (@hasDecl(Codec, "isFreshForSource")) return decoder.isFreshForSource();
            return decoder.phase == .header and decoder.total_input == 0 and decoder.total_output == 0 and !decoder.input_finished;
        }

        fn history(decoder: *const Codec) []u8 {
            if (@hasDecl(Codec, "sourceHistory")) return decoder.sourceHistory();
            return if (wrapped) decoder.raw.history else decoder.history;
        }

        pub fn admit(decoder: *const Codec, receiver: []const u8, scratch: []u8) Codec.Error!void {
            if (overlaps(receiver, scratch) or overlaps(receiver, history(decoder))) return error.InvalidBlockPlan;
            if (@hasDecl(Codec, "validateSourceBorrows")) try decoder.validateSourceBorrows(receiver, scratch);
        }

        pub fn inputRead(decoder: *const Codec) Count {
            if (@hasDecl(Codec, "sourceInputRead")) return decoder.sourceInputRead();
            return decoder.total_input;
        }

        pub fn decodedOutput(decoder: *const Codec) Count {
            if (@hasDecl(Codec, "sourceOutputWritten")) return decoder.sourceOutputWritten();
            return decoder.total_output;
        }

        pub fn step(decoder: *Codec, input: []const u8, observer: anytype) @typeInfo(@TypeOf(Codec.stepBorrowed)).@"fn".return_type.? {
            const limit = history(decoder).len;
            if (@TypeOf(observer) == MemberStep)
                return decoder.stepBorrowedToMemberBoundary(input, limit, observer.observer);
            if (@TypeOf(observer) != void and @hasDecl(Codec, "stepBorrowedWithHeaderEvents"))
                return decoder.stepBorrowedWithHeaderEvents(input, limit, observer);
            return decoder.stepBorrowed(input, limit);
        }

        fn reachedMemberBoundary(decoder: *const Codec, prior_input: Count) bool {
            const checkpoint = decoder.sourceGzipMemberCheckpoint() orelse return false;
            return checkpoint.input_read > prior_input;
        }

        pub fn finishAtEnd(decoder: *Codec) Codec.Error!void {
            if (wrapped) return decoder.finish();
            return error.TruncatedFrame;
        }

        pub fn trailingLen(decoder: *const Codec) Codec.Error!usize {
            if (wrapped) return decoder.trailingPrefix().len;
            var suffix: [8]u8 = undefined;
            return (try decoder.copyTrailingInput(&suffix)).len;
        }

        pub fn canRetry(_: *const Codec, err: Codec.Error) bool {
            return err == error.NeedDictionary;
        }
    };
}

fn validateStorage(options: RangeOptions, history: []u8, input_scratch: []u8, expected_output_len: ?Count, max_output_len: Count) core.Error!void {
    if (input_scratch.len == 0) return error.OutputTooSmall;
    if (overlaps(history, input_scratch)) return error.InvalidBlockPlan;
    if (options.input_len) |len| _ = try absolute(options.input_offset, len);
    if (expected_output_len) |len| {
        if (len > max_output_len) return error.InvalidBlockPlan;
        _ = try absolute(options.output_offset, len);
    }
}
