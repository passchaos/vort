//! Resumable Inflate over caller-owned source, sink and history storage.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const overlaps = @import("../decoder/output_alias.zig").overlaps;
const block_position = @import("../incremental/block_boundary_position.zig");
const block_restart = @import("../incremental/block_restart.zig");
const header_events = @import("../incremental/decoder/gzip_header_events.zig");
const GzipMemberCheckpoint = @import("../incremental/decoder/gzip.zig").MemberCheckpoint;
const ZlibMemberCheckpoint = @import("../incremental/decoder/zlib.zig").MemberCheckpoint;
const Count = core.StreamCount;
const source_decode = @import("../../io/decode_source.zig");
const absolute = source_decode.absolute;
const rangeOptions = source_decode.rangeOptions;
const SourceMode = enum { raw, wrapped, detected_members };

pub const RangeOptions = source_decode.RangeOptions;

const FullFlushPoint = struct {
    /// Absolute compressed offset immediately after the marker, before lookahead.
    marker_end_offset: u64,
    next_output_offset: u64,
};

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
    const SourceDriver = Driver(Raw, .raw);
    return struct {
        const Self = @This();
        pub const Error = Raw.Error || byte_source.Error || byte_sink.Error;
        pub const Options = SourceOptions;
        pub const Result = source_decode.Result;
        pub const Snapshot = source_decode.Snapshot;
        pub const BlockResult = union(enum) { block_boundary: block_position.Position, done: Result };
        pub const BlockHeaderResult = union(enum) { block_header: block_position.Position, done: Result };
        pub const RecoveryPoint = FullFlushPoint;

        options: Options,
        raw: Raw,
        input_scratch: []u8,
        transport: source_decode.Transport(SourceDriver) = .{},
        dictionary_position: block_position.Position = block_position.atByte(0, 0),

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
        /// Retry a pending pause with the method that requested it.
        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            return self.transport.pump(&self.raw, std.mem.asBytes(self), rangeOptions(self.options), self.input_scratch, true, source, sink, {});
        }

        /// Pause at the next nonfinal Deflate block boundary after delivering
        /// its output. The position is relative to this raw stream. Retry a
        /// failed boundary delivery with this method and the same sink offsets.
        pub fn pumpToBlockBoundary(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!BlockResult {
            if (try self.transport.pumpUntil(&self.raw, std.mem.asBytes(self), rangeOptions(self.options), self.input_scratch, true, source, sink, BlockStep{}, .block, SourceDriver.reachedBlockBoundary)) |done|
                return .{ .done = done };
            const at = self.raw.blockBoundaryPosition() orelse unreachable;
            self.dictionary_position = at;
            // The raw decoder may still hold bits from the following block.
            self.transport.need_input = false;
            return .{ .block_boundary = at };
        }

        /// Pause after the next complete block header, once all preceding
        /// plaintext is delivered. Position is relative to this raw stream.
        /// Retry a pending header delivery with this method.
        pub fn pumpToBlockHeaderEnd(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!BlockHeaderResult {
            if (try self.transport.pumpUntil(
                &self.raw,
                std.mem.asBytes(self),
                rangeOptions(self.options),
                self.input_scratch,
                true,
                source,
                sink,
                BlockHeaderStep{},
                .block_header,
                SourceDriver.reachedBlockHeaderEnd,
            )) |done| return .{ .done = done };
            // The reservoir can already contain payload and another header.
            self.transport.need_input = false;
            return .{ .block_header = self.raw.blockHeaderEndPosition() orelse unreachable };
        }

        /// After a payload data error, deliver any produced prefix and scan to
        /// the next full-flush marker. Retry with the same source and sink
        /// offsets after callback failures. Call pump again after success.
        pub fn syncToFullFlush(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!RecoveryPoint {
            const range = rangeOptions(self.options);
            const at = try SourceDriver.synchronize(&self.raw, &self.transport, std.mem.asBytes(self), range, self.input_scratch, source, sink);
            self.dictionary_position = at;
            return recoveryPoint(range, at);
        }

        /// Append out-of-band bytes to the retained window before the first
        /// block or after a delivered block boundary. Progress is unchanged.
        pub fn appendDictionary(self: *Self, dictionary: []const u8) Error!void {
            if (dictionary.len == 0) return;
            if (self.transport.failure) |err| return err;
            if (self.transport.pending.len != 0 or self.transport.boundary_pending != null or self.raw.phase != .block_header)
                return error.InvalidStreamState;
            const at = self.raw.blockBoundaryPosition() orelse return error.InvalidStreamState;
            if (!std.meta.eql(at, self.dictionary_position)) return error.InvalidStreamState;
            const receiver = std.mem.asBytes(self);
            try SourceDriver.admit(&self.raw, receiver, self.input_scratch);
            if (overlaps(receiver, dictionary)) return error.InvalidBlockPlan;
            try self.raw.appendDictionary(dictionary);
        }

        /// Keep the delivered sliding window and start a new source range.
        /// Use the preceding result's offsets when streams are adjacent.
        pub fn nextStreamKeepHistory(self: *Self, options: Options) Error!void {
            if (self.transport.completed == null) return error.InvalidStreamState;
            try validateStorage(rangeOptions(options), self.raw.history, self.input_scratch, options.expected_output_len, options.max_output_len);
            try SourceDriver.admit(&self.raw, std.mem.asBytes(self), self.input_scratch);
            self.raw.resetKeepHistoryWithOptions(try rawOptions(options));
            self.options = options;
            self.transport = .{};
            self.dictionary_position = block_position.atByte(0, 0);
        }
    };
}

pub fn WrappedDecoder(comptime Wrapped: type) type {
    return wrappedDecoder(Wrapped, .wrapped);
}

/// Member publication for either detected wrapper with a format-tagged checkpoint.
pub fn DetectedMemberDecoder(comptime Wrapped: type) type {
    return wrappedDecoder(Wrapped, .detected_members);
}

fn wrappedDecoder(comptime Wrapped: type, comptime mode: SourceMode) type {
    const SourceDriver = Driver(Wrapped, mode);
    const supports_detected_members = @hasDecl(Wrapped, "sourceDetectedMemberCheckpoint");
    const WrappedOptions = struct {
        input_offset: u64 = 0,
        input_len: ?u64 = null,
        output_offset: u64 = 0,
        decode: Wrapped.Options = .{ .allow_trailing_data = true },
        /// Trusted member boundary in the same source and destination range.
        checkpoint: ?SourceDriver.Checkpoint = null,
    };
    return struct {
        const Self = @This();
        pub const Error = Wrapped.Error || byte_source.Error || byte_sink.Error;
        pub const Options = WrappedOptions;
        pub const Result = source_decode.Result;
        pub const Snapshot = source_decode.Snapshot;
        pub const HeaderObserver = header_events.Observer;
        pub const MemberCheckpoint = SourceDriver.Checkpoint;
        pub const MemberResult = union(enum) { member_boundary: MemberCheckpoint, done: Result };
        pub const DetectedMemberCheckpoint = if (supports_detected_members) Wrapped.DetectedMemberCheckpoint else void;
        pub const DetectedMemberResult = union(enum) { member_boundary: DetectedMemberCheckpoint, done: Result };
        pub const BlockResult = union(enum) { block_boundary: block_position.Position, done: Result };
        pub const BlockHeaderResult = union(enum) { block_header: block_position.Position, done: Result };
        pub const RecoveryPoint = FullFlushPoint;

        decoder: Wrapped,
        range: RangeOptions,
        input_scratch: []u8,
        transport: source_decode.Transport(SourceDriver) = .{},

        pub fn init(options: Options, history: []u8, input_scratch: []u8) Error!Self {
            const decoder = try Wrapped.init(options.decode, history);
            if (options.checkpoint) |checkpoint|
                return initFromDecoderAtCheckpoint(rangeOptions(options), decoder, input_scratch, checkpoint);
            return initFromDecoder(rangeOptions(options), decoder, input_scratch);
        }

        /// Adopt a fresh wrapper and resume after a trusted member boundary.
        /// Supply the original source range and destination base. The fresh
        /// decoder can carry configured dictionaries for following members.
        pub fn initFromDecoderAtCheckpoint(options: RangeOptions, decoder: Wrapped, input_scratch: []u8, checkpoint: MemberCheckpoint) Error!Self {
            return initFromDecoderWithCheckpoint(options, decoder, input_scratch, checkpoint, SourceDriver.restoreMemberCheckpoint);
        }

        /// Resume the detected wrapper at a trusted format-tagged boundary.
        /// Use the original source and destination bases and enable concatenation.
        pub fn initAtDetectedMemberCheckpoint(options: Options, history: []u8, input_scratch: []u8, checkpoint: DetectedMemberCheckpoint) Error!Self {
            if (comptime !supports_detected_members) return error.InvalidStreamState;
            if (options.checkpoint != null) return error.InvalidBlockPlan;
            const decoder = try Wrapped.init(options.decode, history);
            return initFromDecoderAtDetectedMemberCheckpoint(rangeOptions(options), decoder, input_scratch, checkpoint);
        }

        /// Adopt a fresh auto decoder, retaining any configured dictionaries.
        pub fn initFromDecoderAtDetectedMemberCheckpoint(options: RangeOptions, decoder: Wrapped, input_scratch: []u8, checkpoint: DetectedMemberCheckpoint) Error!Self {
            if (comptime !supports_detected_members) return error.InvalidStreamState;
            return initFromDecoderWithCheckpoint(options, decoder, input_scratch, checkpoint, Wrapped.restoreDetectedMemberCheckpoint);
        }

        fn initFromDecoderWithCheckpoint(
            options: RangeOptions,
            decoder: Wrapped,
            input_scratch: []u8,
            checkpoint: anytype,
            comptime restore: anytype,
        ) Error!Self {
            var self = try initFromDecoder(options, decoder, input_scratch);
            try restore(&self.decoder, checkpoint);
            if (options.input_len) |len| {
                if (checkpoint.input_read > len) return error.TruncatedFrame;
            }
            _ = try absolute(options.input_offset, checkpoint.input_read);
            _ = try absolute(options.output_offset, checkpoint.output_written);
            self.transport.written = checkpoint.output_written;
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

        /// Pause at the next nonfinal payload block boundary after delivery.
        /// Position is relative to the configured ranges, including preceding
        /// members. Retry a pending block delivery with this method.
        pub fn pumpToBlockBoundary(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: ?HeaderObserver) Error!BlockResult {
            if (try self.transport.pumpUntil(
                &self.decoder,
                std.mem.asBytes(self),
                self.range,
                self.input_scratch,
                self.decoder.options.allow_trailing_data,
                source,
                sink,
                BlockStep{ .observer = observer },
                .block,
                SourceDriver.reachedBlockBoundary,
            )) |done| return .{ .done = done };
            self.transport.need_input = false;
            return .{ .block_boundary = self.decoder.blockBoundaryPosition() orelse unreachable };
        }

        /// Pause after the next complete payload block header, once all
        /// preceding plaintext is delivered. Position is relative to the
        /// configured ranges. The observer receives gzip member-header events.
        /// Retry a pending header delivery with this method.
        pub fn pumpToBlockHeaderEnd(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: ?HeaderObserver) Error!BlockHeaderResult {
            if (try self.transport.pumpUntil(
                &self.decoder,
                std.mem.asBytes(self),
                self.range,
                self.input_scratch,
                self.decoder.options.allow_trailing_data,
                source,
                sink,
                BlockHeaderStep{ .observer = observer },
                .block_header,
                SourceDriver.reachedBlockHeaderEnd,
            )) |done| return .{ .done = done };
            self.transport.need_input = false;
            return .{ .block_header = self.decoder.blockHeaderEndPosition() orelse unreachable };
        }

        /// Save a delivered payload boundary and its history for raw restart.
        /// Wrapper checksum and member state are outside the restart point.
        pub fn captureBlockRestart(self: *const Self, history_output: []u8) Error!block_restart.Point {
            if (self.transport.failure != null or self.transport.pending.len != 0 or self.transport.boundary_pending != null)
                return error.InvalidStreamState;
            const at = self.decoder.blockBoundaryPosition() orelse return error.InvalidStreamState;
            if (at.decoded_offset != self.transport.written) return error.InvalidStreamState;
            if (overlaps(std.mem.asBytes(self), history_output) or overlaps(self.input_scratch, history_output))
                return error.InvalidBlockPlan;
            return self.decoder.captureBlockRestart(history_output);
        }

        /// Recover after a payload data error while keeping the configured
        /// footer checks. Output delivered during recovery is provisional.
        /// Retry callback failures here, then use the ordinary pump methods.
        pub fn syncToFullFlush(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!RecoveryPoint {
            const at = try SourceDriver.synchronize(&self.decoder, &self.transport, std.mem.asBytes(self), self.range, self.input_scratch, source, sink);
            return recoveryPoint(self.range, at);
        }

        fn canCaptureMember(self: *const Self) bool {
            return self.transport.failure == null and self.transport.pending.len == 0 and self.transport.boundary_pending == null;
        }

        /// Available at a member boundary once its plaintext is delivered.
        pub fn memberCheckpoint(self: *const Self) ?MemberCheckpoint {
            if (!self.canCaptureMember()) return null;
            const checkpoint = SourceDriver.memberCheckpoint(&self.decoder) orelse return null;
            if (self.transport.written != checkpoint.output_written) return null;
            return checkpoint;
        }

        /// Capture the delivered member boundary, including the detected format.
        pub fn detectedMemberCheckpoint(self: *const Self) ?DetectedMemberCheckpoint {
            if (comptime !supports_detected_members) return null;
            if (!self.canCaptureMember()) return null;
            const checkpoint = self.decoder.sourceDetectedMemberCheckpoint() orelse return null;
            if (self.transport.written != checkpoint.output_written) return null;
            return checkpoint;
        }

        /// Pause after a zlib or gzip footer, once the sink has accepted that
        /// member's plaintext. The result remembers the selected wrapper.
        pub fn pumpToDetectedMemberBoundary(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: ?HeaderObserver) Error!DetectedMemberResult {
            if (comptime !supports_detected_members) return error.InvalidStreamState;
            if (try self.transport.pumpUntil(
                &self.decoder,
                std.mem.asBytes(self),
                self.range,
                self.input_scratch,
                self.decoder.options.allow_trailing_data,
                source,
                sink,
                DetectedMemberStep{ .observer = observer },
                .detected_member,
                SourceDriver.reachedDetectedMemberBoundary,
            )) |done| return .{ .done = done };
            return .{ .member_boundary = self.detectedMemberCheckpoint() orelse unreachable };
        }

        /// Pause after the next footer in concatenated mode, once that member's
        /// plaintext is delivered. Prefetched input stays buffered. Header
        /// observers receive gzip events.
        pub fn pumpToMemberBoundary(self: *Self, source: byte_source.Source, sink: byte_sink.Sink, observer: ?HeaderObserver) Error!MemberResult {
            if (comptime !@hasDecl(Wrapped, "stepBorrowedToMemberBoundary")) return error.InvalidStreamState;
            if (try self.transport.pumpUntil(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.decoder.options.allow_trailing_data, source, sink, MemberStep{ .observer = observer }, .member, SourceDriver.reachedMemberBoundary)) |done|
                return .{ .done = done };
            return .{ .member_boundary = self.memberCheckpoint() orelse unreachable };
        }
    };
}

const BlockStep = struct { observer: ?header_events.Observer = null };
const BlockHeaderStep = struct { observer: ?header_events.Observer = null };
const MemberStep = struct { observer: ?header_events.Observer };
const DetectedMemberStep = struct { observer: ?header_events.Observer };

fn Driver(comptime Codec: type, comptime mode: SourceMode) type {
    const wrapped = mode != .raw;
    return struct {
        const StepError = @typeInfo(@TypeOf(Codec.stepBorrowed)).@"fn".return_type.?;
        pub const Decoder = Codec;
        pub const Step = @typeInfo(StepError).error_union.payload;
        pub const Boundary = enum { block, block_header, member, detected_member };
        const zlib_checkpoint = @hasDecl(Codec, "sourceZlibMemberCheckpoint");
        const Checkpoint = if (mode == .detected_members)
            Codec.DetectedMemberCheckpoint
        else if (zlib_checkpoint)
            ZlibMemberCheckpoint
        else
            GzipMemberCheckpoint;

        fn isFresh(decoder: *const Codec) bool {
            if (@hasDecl(Codec, "isFreshForSource")) return decoder.isFreshForSource();
            return decoder.phase == .header and decoder.total_input == 0 and decoder.total_output == 0 and !decoder.input_finished;
        }

        fn history(decoder: *const Codec) []u8 {
            if (@hasDecl(Codec, "sourceHistory")) return decoder.sourceHistory();
            return if (wrapped) decoder.raw.history else decoder.history;
        }

        pub fn admit(decoder: *const Codec, receiver: []const u8, scratch: []u8) Codec.Error!void {
            const storage = history(decoder);
            if (overlaps(receiver, scratch) or overlaps(receiver, storage) or overlaps(scratch, storage))
                return error.InvalidBlockPlan;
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

        fn recoveryOutput(decoder: *const Codec, written: Count) []const u8 {
            const undelivered: usize = @intCast(decodedOutput(decoder) - written);
            if (undelivered == 0) return &.{};
            // Each borrowed step writes at most one contiguous history span.
            // On error its end is the current write cursor (or the ring end).
            const storage = history(decoder);
            const cursor = if (@hasDecl(Codec, "sourceHistoryPosition"))
                decoder.sourceHistoryPosition()
            else if (wrapped)
                decoder.raw.history_pos
            else
                decoder.history_pos;
            const end = if (cursor == 0) storage.len else cursor;
            return storage[end - undelivered .. end];
        }

        fn synchronize(
            decoder: *Codec,
            transport: *source_decode.Transport(@This()),
            receiver: []const u8,
            range: RangeOptions,
            scratch: []u8,
            source: byte_source.Source,
            sink: byte_sink.Sink,
        ) source_decode.Transport(@This()).Error!block_position.Position {
            const failure = transport.failure orelse return error.InvalidStreamState;
            switch (failure) {
                error.InvalidDeflateBlockType,
                error.StoredLengthMismatch,
                error.InvalidDynamicBlockHeader,
                error.InvalidHuffmanCode,
                error.InvalidMatch,
                => {},
                else => return error.InvalidStreamState,
            }
            const end = transport.source_end orelse return error.InvalidStreamState;
            if (end > source.len) return error.TruncatedFrame;
            try admit(decoder, receiver, scratch);
            if (sink.max_write_size == 0) return error.SinkWriteFailed;
            // Ordinary pump calls keep reporting the original data error until
            // a marker has been found. Callback errors go to the recovery caller.
            errdefer transport.failure = failure;
            transport.pending = recoveryOutput(decoder, transport.written);
            try transport.drain(sink, range.output_offset);
            while (true) {
                const input = scratch[transport.input_start..transport.input_end];
                const scanned = try decoder.syncToFullFlush(input);
                transport.input_start += scanned.input_read;
                if (scanned.found) {
                    transport.failure = null;
                    // A marker entirely inside the reservoir can leave the
                    // start of the next block there as well.
                    transport.need_input = false;
                    return decoder.blockBoundaryPosition() orelse unreachable;
                }
                const offset = try absolute(range.input_offset, inputRead(decoder));
                if (offset == end) return error.TruncatedFrame;
                try transport.read(source, scratch, offset, end);
            }
        }

        pub fn step(decoder: *Codec, input: []const u8, observer: anytype) StepError {
            const limit = history(decoder).len;
            if (@TypeOf(observer) == BlockStep) {
                if (!wrapped or zlib_checkpoint) return decoder.stepBorrowedToBlockBoundary(input, limit);
                return decoder.stepBorrowedToBlockBoundary(input, limit, observer.observer);
            }
            if (@TypeOf(observer) == BlockHeaderStep) {
                if (!wrapped or zlib_checkpoint) return decoder.stepBorrowedToBlockHeaderEnd(input, limit);
                return decoder.stepBorrowedToBlockHeaderEnd(input, limit, observer.observer);
            }
            if (@TypeOf(observer) == MemberStep) {
                if (mode == .detected_members) return decoder.stepBorrowedToDetectedMemberBoundary(input, limit, observer.observer);
                if (zlib_checkpoint) return decoder.stepBorrowedToMemberBoundary(input, limit);
                return decoder.stepBorrowedToMemberBoundary(input, limit, observer.observer);
            }
            if (@TypeOf(observer) == DetectedMemberStep)
                return decoder.stepBorrowedToDetectedMemberBoundary(input, limit, observer.observer);
            if (@TypeOf(observer) != void and @hasDecl(Codec, "stepBorrowedWithHeaderEvents"))
                return decoder.stepBorrowedWithHeaderEvents(input, limit, observer);
            return decoder.stepBorrowed(input, limit);
        }

        fn reachedBlockBoundary(_: *const Codec, _: Count, stepped: Step) bool {
            return stepped.block_boundary;
        }

        fn reachedBlockHeaderEnd(decoder: *const Codec, _: Count, _: Step) bool {
            return decoder.atBlockHeaderEnd();
        }

        fn memberCheckpoint(decoder: *const Codec) ?Checkpoint {
            if (mode == .detected_members) return decoder.sourceDetectedMemberCheckpoint();
            if (zlib_checkpoint) return decoder.sourceZlibMemberCheckpoint();
            if (@hasDecl(Codec, "sourceGzipMemberCheckpoint")) return decoder.sourceGzipMemberCheckpoint();
            return null;
        }

        fn restoreMemberCheckpoint(decoder: *Codec, checkpoint: Checkpoint) Codec.Error!void {
            if (mode == .detected_members) return decoder.restoreDetectedMemberCheckpoint(checkpoint);
            if (zlib_checkpoint) return decoder.restoreZlibMemberCheckpoint(checkpoint);
            if (@hasDecl(Codec, "restoreGzipMemberCheckpoint")) return decoder.restoreGzipMemberCheckpoint(checkpoint);
            return error.InvalidStreamState;
        }

        fn reachedMemberBoundary(decoder: *const Codec, prior_input: Count, _: Step) bool {
            const checkpoint = memberCheckpoint(decoder) orelse return false;
            return checkpoint.input_read > prior_input;
        }

        fn reachedDetectedMemberBoundary(decoder: *const Codec, prior_input: Count, _: Step) bool {
            const checkpoint = decoder.sourceDetectedMemberCheckpoint() orelse return false;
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

fn recoveryPoint(range: RangeOptions, at: block_position.Position) core.Error!FullFlushPoint {
    return .{
        .marker_end_offset = try absolute(range.input_offset, at.compressed_byte_offset),
        .next_output_offset = try absolute(range.output_offset, at.decoded_offset),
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
