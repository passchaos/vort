//! Callback decoding through the symbol-progressive Brotli history ring.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const byte_sink = @import("../../io/sink.zig");
const source_decode = @import("../../io/decode_source.zig");
const alias = @import("alias.zig");
const borrowed_output = @import("../incremental/borrowed_output.zig");
const decode_memory = @import("../incremental/decode_memory.zig");
const meta_block_boundary = @import("meta_block_boundary.zig");
const SerializedDictionary = @import("../serialized_dictionary.zig").Dictionary;

pub fn Decoder(comptime Codec: type, comptime owned: bool) type {
    const SourceDriver = Driver(Codec, owned);
    const Transport = source_decode.Transport(SourceDriver);
    const Storage = if (owned) std.mem.Allocator else []u8;
    return struct {
        const Self = @This();
        pub const Error = Transport.Error;
        pub const Result = source_decode.Result;
        pub const Snapshot = source_decode.Snapshot;
        pub const OutputLimitFailure = Codec.OutputLimitFailure;
        pub const OutputLimits = Codec.OutputLimits;
        pub const MetaBlockResult = union(enum) { meta_block: meta_block_boundary.Position, done: Result };
        pub const Options = struct {
            input_offset: u64 = 0,
            /// Available bytes at input_offset. Null uses the end of the source.
            input_len: ?u64 = null,
            output_offset: u64 = 0,
            decode: Codec.Options = .{ .allow_trailing_data = true },
        };

        decoder: Codec,
        range: source_decode.RangeOptions,
        input_scratch: []u8,
        allow_trailing_data: bool,
        transport: Transport = .{},

        pub fn init(options: Options, storage: Storage, input_scratch: []u8) Error!Self {
            var self: Self = undefined;
            try self.initInto(options, storage, input_scratch);
            return self;
        }

        /// Initialize fresh or previously deinitialized caller-provided storage.
        pub fn initInto(self: *Self, options: Options, storage: Storage, input_scratch: []u8) Error!void {
            if (input_scratch.len == 0) return error.OutputTooSmall;
            if (options.input_len) |len| _ = try source_decode.absolute(options.input_offset, len);
            if (options.decode.expected_output_len) |len| _ = try source_decode.absolute(options.output_offset, len);
            try validateBorrows(std.mem.asBytes(self), options.decode, if (owned) &.{} else storage, input_scratch, &.{}, null);
            var decode = options.decode;
            // Use the codec's boundary accounting in both modes. The transport
            // checks the declared source end, including any unfetched bytes.
            decode.allow_trailing_data = true;
            self.decoder = Codec.initWithOptions(storage, decode);
            self.range = source_decode.rangeOptions(options);
            self.input_scratch = input_scratch;
            self.allow_trailing_data = options.decode.allow_trailing_data;
            self.transport = .{};
        }

        fn validateBorrows(receiver: []const u8, options: Codec.Options, history: []u8, input_scratch: []u8, retained_header: []const u8, active_profile: ?*decode_memory.Profile) Codec.Error!void {
            const writers = [_][]const u8{
                receiver,
                input_scratch,
                retained_header,
                options.compressed_header_scratch,
                options.metadata_output,
                std.mem.sliceAsBytes(options.metadata_block_lengths),
            };
            const dictionary = options.decode.shared_dictionary;
            try borrowed_output.validate(&.{}, history, &writers, dictionary, dictionary.raw_prefixes);
            const spans = writers ++ .{history};
            try decode_memory.validateProfile(decode_memory.profile(options.decode), options.decode, null, &spans);
            try decode_memory.validateProfile(active_profile, options.decode, null, &spans);
        }

        pub fn deinit(self: *Self) void {
            if (owned) self.decoder.deinit();
            self.* = undefined;
        }

        /// Retry callback failures with the same stable source and sink.
        /// The returned offsets delimit the stream and its delivered output.
        pub fn pump(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!Result {
            if (self.outputLimitFailure() != null) return error.OutputLimitExceeded;
            return self.transport.pump(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.allow_trailing_data, source, sink, {});
        }

        /// Continue with the next independent stream in the original source
        /// range and destination mapping. Preserve prefetched suffix bytes.
        /// The previous result must have been fully delivered to the sink.
        pub fn nextStream(self: *Self, options: Codec.Options) Error!void {
            const completed = self.transport.completed orelse return error.InvalidStreamState;
            const end = self.transport.source_end orelse unreachable;
            if (options.expected_output_len) |len| _ = try source_decode.absolute(completed.next_output_offset, len);

            var decode = options;
            decode.decode = decode_memory.nextDecodeOptions(self.decoder.options.decode, options.decode);
            decode.allow_trailing_data = true;
            const history = if (owned) self.decoder.history.allocatedSlice() else self.decoder.history;
            const retained_header = if (owned) self.decoder.compressed_header.allocatedSlice() else &.{};
            const active_profile = if (owned) self.decoder.active_memory_profile else null;
            try validateBorrows(std.mem.asBytes(self), decode, history, self.input_scratch, retained_header, active_profile);
            const next_transport = try self.transport.continueInput(self.decoder.trailingInput());
            try self.decoder.nextFrame(decode);
            self.range = .{
                .input_offset = completed.next_input_offset,
                .input_len = end - completed.next_input_offset,
                .output_offset = completed.next_output_offset,
            };
            self.allow_trailing_data = options.allow_trailing_data;
            self.transport = next_transport;
        }

        /// Deliver plaintext and metadata through one meta-block. Retry a
        /// sink refusal with this call and the same source and sink offsets.
        pub fn pumpNextMetaBlock(self: *Self, source: byte_source.Source, sink: byte_sink.Sink) Error!MetaBlockResult {
            if (self.outputLimitFailure() != null) return error.OutputLimitExceeded;
            if (try self.transport.pumpUntil(&self.decoder, std.mem.asBytes(self), self.range, self.input_scratch, self.allow_trailing_data, source, sink, MetaBlockStep{}, .next, SourceDriver.reachedMetaBlock)) |done|
                return .{ .done = done };
            const position = self.decoder.metaBlockBoundary() orelse unreachable;
            // The codec may advance with sub-byte lookahead already staged.
            self.transport.need_input = false;
            return .{ .meta_block = position };
        }

        pub fn snapshot(self: *const Self) Snapshot {
            return self.transport.snapshot(&self.decoder);
        }

        pub fn decodeSnapshot(self: *const Self) Codec.Snapshot {
            return self.decoder.snapshot();
        }

        pub fn outputLimitFailure(self: *const Self) ?OutputLimitFailure {
            return self.decoder.outputLimitFailure();
        }

        /// Change caps for a pending output refusal without resetting the source.
        pub fn retryOutputLimits(self: *Self, limits: OutputLimits) Error!void {
            try self.decoder.retryOutputLimits(limits);
            self.transport.need_input = false;
        }

        pub fn attachRawDictionary(self: *Self, prefix: []const u8) Error!void {
            if (self.transport.failure) |err| return err;
            if (alias.overlaps(self.input_scratch, prefix) or alias.overlaps(std.mem.asBytes(self), prefix))
                return error.InvalidBlockPlan;
            try self.decoder.attachRawDictionary(prefix);
        }

        pub fn attachSerializedDictionary(self: *Self, dictionary: *const SerializedDictionary) Error!void {
            if (self.transport.failure) |err| return err;
            if (alias.serializedDictionaryOverlaps(self.input_scratch, dictionary) or alias.serializedDictionaryOverlaps(std.mem.asBytes(self), dictionary))
                return error.InvalidBlockPlan;
            try self.decoder.attachSerializedDictionary(dictionary);
        }

        pub fn setMetadataObserver(self: *Self, observer: ?Codec.MetadataObserver) void {
            self.decoder.setMetadataObserver(observer);
        }

        /// Expand the caller-owned entropy header scratch between pump calls.
        pub fn replaceCompressedHeaderScratch(self: *Self, scratch: []u8) Error!void {
            if (comptime owned) @compileError("SourceDecoder grows compressed header storage from its allocator");
            if (self.transport.failure) |err| return err;
            try self.decoder.validateSourceBorrows(std.mem.asBytes(self), self.input_scratch, scratch);
            try self.decoder.replaceCompressedHeaderScratch(scratch);
        }
    };
}

const MetaBlockStep = struct {};

fn Driver(comptime Codec: type, comptime owned: bool) type {
    return struct {
        pub const Decoder = Codec;
        pub const tail_capacity = @import("../incremental/copy_decoder.zig").trailing_capacity;

        pub fn admit(decoder: *const Codec, receiver: []const u8, scratch: []u8) Codec.Error!void {
            try decoder.validateSourceBorrows(receiver, scratch, &.{});
        }

        pub fn inputRead(decoder: *const Codec) core.StreamCount {
            return if (owned) decoder.frame_input_read else decoder.total_input;
        }

        pub fn decodedOutput(decoder: *const Codec) core.StreamCount {
            return if (owned) decoder.frame_output_written else decoder.total_output;
        }

        pub fn step(decoder: *Codec, input: []const u8, context: anytype) Codec.Error!Codec.BorrowedStepResult {
            if (@TypeOf(context) == MetaBlockStep)
                return decoder.stepBorrowedToMetaBlock(input, std.math.maxInt(usize));
            return decoder.stepBorrowed(input, std.math.maxInt(usize));
        }

        fn reachedMetaBlock(_: *const Codec, _: core.StreamCount, stepped: Codec.BorrowedStepResult) bool {
            return stepped.block_boundary;
        }

        pub fn trailingLen(decoder: *const Codec) Codec.Error!usize {
            return decoder.trailingInput().len;
        }

        pub fn finishAtEnd(decoder: *Codec) Codec.Error!void {
            try decoder.finish();
            if (decoder.phase != .done) return error.TruncatedFrame;
        }

        pub fn canRetry(decoder: *const Codec, err: Codec.Error) bool {
            if (err == error.OutputLimitExceeded) return decoder.outputLimitFailure() != null;
            return if (owned) false else err == error.UnsupportedBrotliFeature and decoder.header_storage_exhausted;
        }
    };
}
