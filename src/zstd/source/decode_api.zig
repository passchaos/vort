//! One-shot and resumable public decoding of source-backed Zstandard frames
//! and streams.
//!
//! The caller owns the random-access source, the destination and every
//! workspace slice. `inspect*` walks only element and block headers to report
//! exact boundaries and, where the wire carries them, decoded sizes.
//! `decode*` executes data frames through the transactional frame executor and
//! advances skippable frames without reading their payloads. `Cursor` adds
//! caller-driven element traversal and per-frame decoding so a large
//! concatenated stream can be processed with one frame-sized destination.
//!
//! A failed decode may leave a committed prefix in the destination because the
//! executor publishes each complete block. Callers that need all-or-nothing
//! output should decode into their own staging buffer and publish after
//! success. Fixed destinations must be large enough for the whole stream; a
//! full destination returns `OutputTooSmall` without discarding committed
//! blocks. The append forms keep committed output on error.
//!
//! Destination storage (including all append capacity) must be disjoint from
//! every workspace. Both must be disjoint from configured dictionary/catalog
//! storage, and workspaces must be mutually disjoint. Alias refusal is
//! `InvalidBlockPlan` before payload execution or output growth. The opaque
//! source context and backing bytes must remain independent of all mutable
//! storage for the complete operation; their ranges cannot be inferred here.
const std = @import("std");
const core = @import("../../core.zig");
const byte_source = @import("../../io/source.zig");
const history_workspace = @import("../decode/history_workspace.zig");
const frame_count_limit = @import("../frame/count_limit.zig");
const frame_executor = @import("frame_executor.zig");
const source_frame = @import("frame.zig");
const source_input = @import("input.zig");
const stream_cursor = @import("stream_cursor.zig");
const stream_progress = @import("stream_progress.zig");
const legacy_decoder = @import("../legacy/decoder.zig");
const legacy_frame_executor = @import("legacy_frame_executor.zig");
const legacy_stream = @import("../legacy/stream.zig");
const block_limit = @import("../frame/block_limit.zig");
const output_alias = @import("output_alias.zig");

const Count = core.StreamCount;
const count = core.stream_count;

pub const Error = core.Error || byte_source.Error || std.mem.Allocator.Error ||
    error{WorkingMemoryLimitExceeded};

pub fn Facade(comptime Support: type) type {
    return struct {
        pub const Workspace = struct {
            /// At least `requiredLen(window, dictionary.len)` bytes.
            history: []u8,
            /// At least min(Block_Maximum_Size, max_block_size) bytes for a
            /// current frame, or max_block_size plus three for a legacy frame.
            staging: []u8,
            /// At least the reverse-reader minimum page length.
            literal_page: []u8,
            /// At least the reverse-reader minimum page length.
            sequence_page: []u8,
            /// At least `legacyWorkspaceLen` bytes, aligned to
            /// `legacyWorkspaceAlignment`, when the stream holds a frame of
            /// an earlier format. It holds the driver of the frame's stream
            /// and the buffers of one block.
            legacy: []u8 = &.{},
        };

        /// Size of the legacy part of a workspace.
        pub fn legacyWorkspaceLen() usize {
            return legacy_frame_executor.workspaceLen();
        }

        /// Alignment of the legacy part of a workspace.
        pub const legacyWorkspaceAlignment = legacy_frame_executor.workspace_alignment;

        pub const Options = struct {
            format: stream_cursor.FrameFormat = .standard,
            /// Used for ID-less frames and as a fallback for a declared ID.
            dictionary: ?Support.DecodeDictionary = null,
            /// Resolves declared nonzero dictionary IDs before the fallback.
            dictionary_set: ?Support.DecodeDictionarySet = null,
            frame_decoded_max: Count = std.math.maxInt(Count),
            ignore_checksum: bool = false,
            /// Reject a larger advertised window before looking up a dictionary
            /// or reading a block header. Independent of workspace capacity.
            max_window_size: Count = std.math.maxInt(Count),
            /// Maximum serialized or regenerated block bytes (1 through 128 KiB).
            max_block_size: usize = block_limit.maximum,
        };

        pub const StreamOptions = struct {
            format: stream_cursor.FrameFormat = .standard,
            /// Used for ID-less data frames and as a fallback for a declared ID.
            dictionary: ?Support.DecodeDictionary = null,
            /// Resolves declared nonzero dictionary IDs before the fallback.
            dictionary_set: ?Support.DecodeDictionarySet = null,
            frame_decoded_max: Count = std.math.maxInt(Count),
            total_decoded_max: Count = std.math.maxInt(Count),
            /// Limit on the combined number of data and skippable frames,
            /// including empty frames. The first excess valid header returns
            /// `OutputLimitExceeded` before its frame body is processed.
            /// For cursor traversal, set the limit at cursor initialization.
            max_frames: Count = frame_count_limit.unlimited,
            /// Cumulative payload bytes of skippable frames. The source
            /// reader refuses an over-budget header before advancing past it.
            max_skippable_bytes: Count = std.math.maxInt(Count),
            ignore_checksum: bool = false,
            /// Maximum advertised window of each inspected or decoded data
            /// frame. Header-only cursor traversal and `skipData` ignore it.
            max_window_size: Count = std.math.maxInt(Count),
            /// Maximum serialized or regenerated block bytes (1 through 128 KiB).
            max_block_size: usize = block_limit.maximum,
        };

        pub const FrameInfo = struct {
            /// Selects the legacy workspace when this frame uses v0.1–v0.7.
            legacy_version: ?legacy_decoder.Version = null,
            content_size: ?u64,
            has_checksum: bool,
            single_segment: bool,
            window_size: u64,
            block_size_max: usize,
            dictionary_id: u32,
            /// Exact for all-Raw/RLE frames; otherwise the declared content
            /// size when present. Null when a compressed frame omits it.
            decoded_size: ?Count,
            frame_end_offset: u64,
        };

        pub const Result = struct {
            decoded_len: Count,
            frame_end_offset: u64,
        };

        pub const StreamInfo = struct {
            /// Null when any compressed frame omits its declared content size.
            total_decoded: ?Count,
            stream_end_offset: u64,
            data_frames: usize,
            skippable_frames: usize,
            skippable_bytes: Count = 0,
        };

        pub const StreamResult = struct {
            decoded_len: Count,
            stream_end_offset: u64,
            data_frames: usize,
            skippable_frames: usize,
            skippable_bytes: Count = 0,
        };

        pub const StreamCheckpoint = stream_progress.Checkpoint;
        pub const StreamProgress = stream_progress.Progress;
        pub const StreamOutcome = union(enum) {
            complete: StreamProgress,
            failed: struct {
                err: Error,
                progress: StreamProgress,
                /// Present when a data frame header was admitted for decode.
                frame: ?DataFrameInfo,
            },
        };

        const StreamObservation = struct {
            progress: StreamProgress,
            frame: ?DataFrameInfo = null,
        };

        pub const DataFrameInfo = struct {
            /// Absolute source offset of the frame's first byte.
            offset: u64,
            dictionary_id: u32,
            window_size: u64,
            content_size: ?u64,
            has_checksum: bool,
            single_segment: bool,
            block_size_max: usize,
        };

        pub const SkippableFrameInfo = struct {
            /// Absolute source offset of the skippable frame's first byte.
            offset: u64,
            skippable_id: u4,
            payload_offset: u64,
            payload_len: u64,
            /// Absolute offset of the next stream element.
            next_offset: u64,
        };

        /// A frame of an earlier format, whose header the cursor parses.
        pub const LegacyFrameInfo = struct {
            /// Absolute source offset of the frame's first byte.
            offset: u64,
            version: legacy_decoder.Version,
            /// Null for the formats before 0.4, which state no window.
            window_size: ?u64,
            /// The size the header declares. Only a frame of 0.7 must decode
            /// to it: the tool of 0.6 writes a wrong one for large frames.
            content_size: ?u64,
            has_checksum: bool,
            dictionary_id: u32,
        };

        pub const StreamElement = union(enum) {
            data: DataFrameInfo,
            skippable: SkippableFrameInfo,
            legacy: LegacyFrameInfo,
        };

        fn frameInfo(frame: source_frame.DataFrameLayout) DataFrameInfo {
            return .{
                .offset = frame.available.offset,
                .dictionary_id = frame.header.dictionary_id,
                .window_size = frame.header.window_size,
                .content_size = frame.header.content_size,
                .has_checksum = frame.header.has_checksum,
                .single_segment = frame.header.single_segment,
                .block_size_max = frame.header.block_size_max,
            };
        }

        // Shared with the seekable source adapter; public facades export only
        // the caller-facing options and operations, not this prepared state.
        pub const FrameState = Support.State;
        pub const Parsed = struct {
            frame: source_frame.DataFrameLayout,
            dictionary: ?Support.DecodeDictionary,
            dictionary_id: u32,
            dictionary_content: []const u8,
        };

        fn legacyFrameInfo(frame: source_frame.LegacyFrameLayout) LegacyFrameInfo {
            return .{
                .offset = frame.available.offset,
                .version = frame.version,
                .window_size = if (frame.header.window_size) |window| @as(u64, window) else null,
                .content_size = frame.header.content_size,
                .has_checksum = frame.header.checksum,
                .dictionary_id = frame.header.dictionary_id,
            };
        }

        /// The fields a frame of an earlier format shares with a data frame
        /// in the report of a failed stream decode.
        fn legacyAsDataFrameInfo(frame: source_frame.LegacyFrameLayout) DataFrameInfo {
            return .{
                .offset = frame.available.offset,
                .dictionary_id = frame.header.dictionary_id,
                .window_size = frame.header.window_size orelse 0,
                .content_size = frame.header.content_size,
                .has_checksum = frame.header.checksum,
                .single_segment = frame.header.single_segment,
                .block_size_max = legacy_stream.block_size_max,
            };
        }

        /// Walk the block headers of a frame of an earlier format without
        /// decoding any block. Only a frame of 0.7 declares a size that its
        /// output must match.
        fn inspectLegacyFrameLayout(
            frame: source_frame.LegacyFrameLayout,
            frame_decoded_max: Count,
            max_block_size: usize,
        ) Error!InspectedFrame {
            const end = try source_frame.findLegacyFrameEndWithLimit(frame, max_block_size);
            const declared: ?Count = if (frame.version == .v07) frame.header.content_size else null;
            if (declared) |expected| {
                if (end.uncompressed_decoded > expected or (!end.compressed and end.uncompressed_decoded != expected))
                    return error.SizeMismatch;
            }
            const decoded_size: ?Count = if (end.compressed) declared else end.uncompressed_decoded;
            const decoded_min = decoded_size orelse end.uncompressed_decoded;
            if (decoded_min > frame_decoded_max)
                return error.OutputLimitExceeded;
            return .{
                .info = .{
                    .legacy_version = frame.version,
                    .content_size = frame.header.content_size,
                    .has_checksum = frame.header.checksum,
                    .single_segment = frame.header.single_segment,
                    .window_size = frame.header.window_size orelse 0,
                    .block_size_max = legacy_stream.block_size_max,
                    .dictionary_id = frame.header.dictionary_id,
                    .decoded_size = decoded_size,
                    .frame_end_offset = end.end_offset,
                },
                .decoded_min = decoded_min,
            };
        }

        /// Decode one frame of an earlier format into caller-owned
        /// destination. A frame that names a dictionary needs the one of
        /// that ID, and a dictionary in the format of the frame also lends
        /// its tables.
        fn decodeLegacyFrameIntoObserved(
            frame: source_frame.LegacyFrameLayout,
            destination: []u8,
            workspace: Workspace,
            options: Options,
            failed_output_written: ?*usize,
        ) Error!Result {
            try output_alias.validateOperation(destination, workspace, options);
            var history: history_workspace.Binding = undefined;
            var executor = try openLegacyFrame(frame, workspace, options, &history);
            var written: usize = 0;
            errdefer if (failed_output_written) |published| {
                published.* = written;
            };
            while (executor.phase != .done) {
                switch (executor.phase) {
                    .drain => {
                        const result = try executor.drain(destination[written..]);
                        written += result.written;
                        if (result.status == .need_output)
                            return error.OutputTooSmall;
                    },
                    else => try executor.execute(),
                }
            }
            return .{
                .decoded_len = executor.frame_decoded,
                .frame_end_offset = try executor.frameEndOffset(),
            };
        }

        /// Start the history ring for a frame of an earlier format and its
        /// executor. A frame that states no window uses the whole history
        /// workspace, and its matches may then fail when they reach further.
        fn openLegacyFrame(
            frame: source_frame.LegacyFrameLayout,
            workspace: Workspace,
            options: Options,
            history: *history_workspace.Binding,
        ) Error!legacy_frame_executor.LegacyExecutor {
            const dictionary = try admitLegacyFrame(frame, options);
            const window = frame.header.window_size orelse count.fromLocal(workspace.history.len);
            const history_len: usize = if (dictionary) |value| value.content.len else 0;
            const buffers = [_][]const u8{ workspace.legacy, workspace.staging, workspace.history, workspace.literal_page, workspace.sequence_page };
            for (buffers, 0..) |buffer, i| try output_alias.validateRegions(buffer, buffers[i + 1 ..]);
            history.* = try history_workspace.Binding.init(workspace.history);
            try history.beginFrame(window, history_len);
            // A dictionary in the format of the frame lends its tables.
            const legacy_dictionary: []const u8 = if (dictionary) |value| value.legacy_bytes orelse value.content else &.{};
            return legacy_frame_executor.LegacyExecutor.init(
                frame,
                workspace.legacy,
                history,
                workspace.staging,
                legacy_dictionary,
                .{
                    .frame_decoded_max = options.frame_decoded_max,
                    .ignore_checksum = options.ignore_checksum,
                    .max_block_size = options.max_block_size,
                },
            );
        }

        fn decodeLegacyFrameAppend(
            frame: source_frame.LegacyFrameLayout,
            allocator: std.mem.Allocator,
            out: *std.ArrayList(u8),
            workspace: Workspace,
            options: Options,
        ) Error!Result {
            try validateAppend(out, workspace, options);
            var history: history_workspace.Binding = undefined;
            var executor = try openLegacyFrame(frame, workspace, options, &history);
            var buffer: [4096]u8 = undefined;
            while (executor.phase != .done) {
                switch (executor.phase) {
                    .drain => {
                        const result = try executor.drain(&buffer);
                        try validateAppend(out, workspace, options);
                        try out.ensureUnusedCapacity(allocator, result.written);
                        try validateAppend(out, workspace, options);
                        out.appendSliceAssumeCapacity(buffer[0..result.written]);
                    },
                    else => try executor.execute(),
                }
            }
            return .{
                .decoded_len = executor.frame_decoded,
                .frame_end_offset = try executor.frameEndOffset(),
            };
        }

        fn resolveDictionary(
            header_id: u32,
            dictionary: ?Support.DecodeDictionary,
            dictionary_set: ?Support.DecodeDictionarySet,
        ) Error!?Support.DecodeDictionary {
            if (header_id == 0) return dictionary;
            if (dictionary_set) |set|
                if (set.find(header_id)) |entry| return entry;
            const fallback = dictionary orelse return error.NeedDictionary;
            if (fallback.id != header_id) return error.DictionaryMismatch;
            return fallback;
        }

        fn admitLegacyFrame(frame: source_frame.LegacyFrameLayout, options: anytype) Error!?Support.DecodeDictionary {
            // v0.1 to v0.3 support neither a dictionary nor a declared window.
            const window = frame.header.window_size orelse return null;
            if (window > options.max_window_size) return error.OutputLimitExceeded;
            return resolveDictionary(frame.header.dictionary_id, options.dictionary, options.dictionary_set);
        }

        pub fn admitFrame(
            frame: source_frame.DataFrameLayout,
            options: anytype,
        ) Error!Parsed {
            if (frame.header.window_size > options.max_window_size)
                return error.OutputLimitExceeded;
            const dictionary_id = frame.header.dictionary_id;
            const dictionary = try resolveDictionary(
                dictionary_id,
                options.dictionary,
                options.dictionary_set,
            );
            return .{
                .frame = frame,
                .dictionary = dictionary,
                .dictionary_id = dictionary_id,
                .dictionary_content = if (dictionary) |value| value.content else &.{},
            };
        }

        const InspectedFrame = struct {
            info: FrameInfo,
            decoded_min: Count,
        };

        fn inspectData(frame: source_frame.DataHeader, options: anytype) Error!InspectedFrame {
            return switch (frame) {
                .data => |data| blk: {
                    _ = try admitFrame(data, options);
                    break :blk inspectFrameLayout(data, options.frame_decoded_max, options.max_block_size);
                },
                .legacy => |legacy| blk: {
                    _ = try admitLegacyFrame(legacy, options);
                    break :blk inspectLegacyFrameLayout(legacy, options.frame_decoded_max, options.max_block_size);
                },
            };
        }

        fn inspectFrameLayout(
            frame: source_frame.DataFrameLayout,
            frame_decoded_max: Count,
            max_block_size: usize,
        ) Error!InspectedFrame {
            var total: Count = 0;
            var all_uncompressed = true;
            var offset = frame.first_block_offset;
            while (true) {
                const block = try source_frame.parseBlockWithLimit(frame, offset, max_block_size);
                if (block.header.kind == .compressed) {
                    all_uncompressed = false;
                } else {
                    total = try count.addLocal(
                        total,
                        block.header.declared_len,
                    );
                }
                offset = block.next_header_offset;
                if (block.header.last) break;
            }
            // Raw and RLE lengths are exact even when compressed blocks
            // prevent inspection from determining the whole decoded size.
            if (frame.header.content_size) |expected| {
                if (total > expected or (all_uncompressed and total != expected))
                    return error.SizeMismatch;
            }
            const decoded_size: ?Count = if (all_uncompressed)
                total
            else
                frame.header.content_size;
            const decoded_min = decoded_size orelse total;
            if (decoded_min > frame_decoded_max)
                return error.OutputLimitExceeded;
            if (frame.header.has_checksum) {
                const end = try frame.available.end();
                if (offset > end or end - offset < 4)
                    return error.TruncatedFrame;
                offset += 4;
            }
            return .{
                .info = .{
                    .content_size = frame.header.content_size,
                    .has_checksum = frame.header.has_checksum,
                    .single_segment = frame.header.single_segment,
                    .window_size = frame.header.window_size,
                    .block_size_max = frame.header.block_size_max,
                    .dictionary_id = frame.header.dictionary_id,
                    .decoded_size = decoded_size,
                    .frame_end_offset = offset,
                },
                .decoded_min = decoded_min,
            };
        }

        /// Walk block headers without reading payloads or decoding entropy.
        /// The checksum footer is range-checked but its value is not compared.
        /// Without a declared content size, compressed blocks contribute no
        /// bytes to the lower bound checked against the decoded cap.
        pub fn inspect(
            source: byte_source.Source,
            options: Options,
        ) Error!FrameInfo {
            try block_limit.validate(options.max_block_size);
            const frame = try source_frame.parseSingleFrameHeader(try streamRange(source), options.format);
            return (try inspectData(frame, options)).info;
        }

        pub fn decodedSize(
            source: byte_source.Source,
            options: Options,
        ) Error!?Count {
            return (try inspect(source, options)).decoded_size;
        }

        pub fn openFrame(
            parsed: Parsed,
            workspace: Workspace,
            options: Options,
            container_decoded_size: ?Count,
            history: *history_workspace.Binding,
            state: *Support.State,
        ) Error!frame_executor.Executor(
            Support.HuffmanCodec,
            Support.SequenceCodec,
        ) {
            const required_history = try history_workspace.requiredLen(
                parsed.frame.header.window_size,
                parsed.dictionary_content.len,
            );
            if (workspace.history.len < required_history)
                return error.OutputTooSmall;
            history.* = try history_workspace.Binding.init(workspace.history);
            try history.beginFrame(
                parsed.frame.header.window_size,
                parsed.dictionary_content.len,
            );
            state.* = try Support.initialState(parsed.dictionary);
            return frame_executor.Executor(
                Support.HuffmanCodec,
                Support.SequenceCodec,
            ).init(
                parsed.frame,
                state,
                history,
                parsed.dictionary_content,
                parsed.dictionary_id,
                workspace.staging,
                workspace.literal_page,
                workspace.sequence_page,
                .{
                    .frame_decoded_max = options.frame_decoded_max,
                    .container_decoded_size = container_decoded_size,
                    .ignore_checksum = options.ignore_checksum,
                    .max_block_size = options.max_block_size,
                },
            );
        }

        fn decodeFrameInto(
            frame: source_frame.DataHeader,
            destination: []u8,
            workspace: Workspace,
            options: Options,
        ) Error!Result {
            return switch (frame) {
                .data => |data| decodeFrameIntoObserved(try admitFrame(data, options), destination, workspace, options, null),
                .legacy => |legacy| decodeLegacyFrameIntoObserved(legacy, destination, workspace, options, null),
            };
        }

        fn decodeFrameIntoObserved(
            parsed: Parsed,
            destination: []u8,
            workspace: Workspace,
            options: Options,
            failed_output_written: ?*usize,
        ) Error!Result {
            try output_alias.validateOperation(destination, workspace, options);
            var history: history_workspace.Binding = undefined;
            var state: Support.State = undefined;
            var executor = try openFrame(
                parsed,
                workspace,
                options,
                null,
                &history,
                &state,
            );
            var written: usize = 0;
            errdefer if (failed_output_written) |published| {
                published.* = written;
            };
            while (executor.snapshot().phase != .done) {
                switch (executor.snapshot().phase) {
                    .drain => {
                        const result = try executor.drain(destination[written..]);
                        written += result.written;
                        if (result.status == .need_output)
                            return error.OutputTooSmall;
                    },
                    else => try executor.execute(),
                }
            }
            return .{
                .decoded_len = state.frame_decoded,
                .frame_end_offset = try executor.frameEndOffset(),
            };
        }

        fn decodeFrameAppend(
            parsed: Parsed,
            allocator: std.mem.Allocator,
            out: *std.ArrayList(u8),
            workspace: Workspace,
            options: Options,
        ) Error!Result {
            try validateAppend(out, workspace, options);
            var history: history_workspace.Binding = undefined;
            var state: Support.State = undefined;
            var executor = try openFrame(
                parsed,
                workspace,
                options,
                null,
                &history,
                &state,
            );
            // A declared content size gives the exact destination span. Grow
            // the caller list once and drain straight into its spare capacity
            // instead of copying through a small stack buffer. The list length
            // is published only after the frame completes; an error keeps the
            // bytes already drained, matching the existing append contract.
            if (parsed.frame.header.content_size) |declared| {
                if (declared > options.frame_decoded_max)
                    return error.OutputLimitExceeded;
                if (declared != 0) {
                    const size = try count.toLocal(declared);
                    const start = out.items.len;
                    const needed = std.math.add(usize, start, size) catch
                        return error.IntegerOverflow;
                    try out.ensureTotalCapacity(allocator, needed);
                    try validateAppend(out, workspace, options);
                    var written: usize = 0;
                    errdefer out.items.len = start + written;
                    while (executor.snapshot().phase != .done) {
                        switch (executor.snapshot().phase) {
                            .drain => {
                                const result = try executor.drain(
                                    out.items.ptr[start + written ..][0 .. size - written],
                                );
                                written += result.written;
                                if (result.status == .need_output)
                                    return error.OutputTooSmall;
                            },
                            else => try executor.execute(),
                        }
                    }
                    if (written != size) return error.SizeMismatch;
                    out.items.len = start + written;
                    return .{
                        .decoded_len = state.frame_decoded,
                        .frame_end_offset = try executor.frameEndOffset(),
                    };
                }
            }
            var buffer: [4096]u8 = undefined;
            while (executor.snapshot().phase != .done) {
                switch (executor.snapshot().phase) {
                    .drain => {
                        const result = try executor.drain(&buffer);
                        try validateAppend(out, workspace, options);
                        try out.ensureUnusedCapacity(allocator, result.written);
                        try validateAppend(out, workspace, options);
                        out.appendSliceAssumeCapacity(buffer[0..result.written]);
                    },
                    else => try executor.execute(),
                }
            }
            return .{
                .decoded_len = state.frame_decoded,
                .frame_end_offset = try executor.frameEndOffset(),
            };
        }

        /// Decode one complete data frame into caller-owned destination.
        pub fn decodeInto(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            options: Options,
        ) Error!Result {
            try block_limit.validate(options.max_block_size);
            try output_alias.validateOperation(destination, workspace, options);
            const frame = try source_frame.parseSingleFrameHeader(try streamRange(source), options.format);
            return decodeFrameInto(frame, destination, workspace, options);
        }

        /// Append one decoded frame to a growable caller list. Output is
        /// published block by block; the list keeps the committed prefix on
        /// error, so callers that need all-or-nothing output must truncate it.
        pub fn decodeAppend(
            allocator: std.mem.Allocator,
            source: byte_source.Source,
            workspace: Workspace,
            out: *std.ArrayList(u8),
            options: Options,
        ) Error!Result {
            try block_limit.validate(options.max_block_size);
            try validateAppend(out, workspace, options);
            const frame = try source_frame.parseSingleFrameHeader(try streamRange(source), options.format);
            return switch (frame) {
                .data => |data| decodeFrameAppend(try admitFrame(data, options), allocator, out, workspace, options),
                .legacy => |legacy| decodeLegacyFrameAppend(legacy, allocator, out, workspace, options),
            };
        }

        /// Decode into a newly allocated buffer.
        pub fn decodeAlloc(
            allocator: std.mem.Allocator,
            source: byte_source.Source,
            workspace: Workspace,
            options: Options,
        ) Error![]u8 {
            var output: std.ArrayList(u8) = .empty;
            errdefer output.deinit(allocator);
            _ = try decodeAppend(allocator, source, workspace, &output, options);
            return output.toOwnedSlice(allocator);
        }

        fn streamRange(source: byte_source.Source) Error!source_input.Range {
            return source_input.Range.init(source, 0, source.len);
        }

        fn frameOptions(
            options: StreamOptions,
            frame_decoded_max: Count,
        ) Options {
            return .{
                .format = options.format,
                .dictionary = options.dictionary,
                .dictionary_set = options.dictionary_set,
                .frame_decoded_max = frame_decoded_max,
                .ignore_checksum = options.ignore_checksum,
                .max_window_size = options.max_window_size,
                .max_block_size = options.max_block_size,
            };
        }

        /// Walk every element header and every data-frame block header without
        /// reading payloads or decoding entropy. Enforce the cumulative cap
        /// against the known lower bound even when the exact total is unknown.
        pub fn inspectStream(
            source: byte_source.Source,
            options: StreamOptions,
        ) Error!StreamInfo {
            try block_limit.validate(options.max_block_size);
            const range = try streamRange(source);
            var cursor = stream_cursor.Cursor.initWithLimits(range, options.format, .{
                .max_frames = options.max_frames,
                .max_skippable_bytes = options.max_skippable_bytes,
            });
            var total_min: Count = 0;
            var total_known = true;
            var data_frames: usize = 0;
            var skippable_frames: usize = 0;
            while (try cursor.next()) |element| {
                const frame: source_frame.DataHeader = switch (element) {
                    .skippable => {
                        skippable_frames += 1;
                        continue;
                    },
                    .data => |data| .{ .data = data },
                    .legacy => |legacy| .{ .legacy = legacy },
                };
                const inspected = try inspectData(frame, options);
                total_min = try count.add(total_min, inspected.decoded_min);
                if (total_min > options.total_decoded_max) return error.OutputLimitExceeded;
                total_known = total_known and inspected.info.decoded_size != null;
                data_frames += 1;
                try cursor.finishData(inspected.info.frame_end_offset);
            }
            return .{
                .total_decoded = if (total_known) total_min else null,
                .stream_end_offset = cursor.offset(),
                .data_frames = data_frames,
                .skippable_frames = skippable_frames,
                .skippable_bytes = cursor.skippable_bytes,
            };
        }

        fn remainingCap(total: Count, maximum: Count) Error!Count {
            if (total > maximum) return error.OutputLimitExceeded;
            return maximum - total;
        }

        fn validateAppend(out: *std.ArrayList(u8), workspace: Workspace, options: anytype) Error!void {
            try output_alias.validateOperation(out.allocatedSlice(), workspace, options);
            try output_alias.validateOperation(std.mem.asBytes(out), workspace, options);
            try output_alias.validateRegions(std.mem.asBytes(out), &.{out.allocatedSlice()});
        }

        /// Decode every data frame into caller-owned destination while
        /// advancing skippable frames without reading their payloads.
        pub fn decodeStreamInto(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            options: StreamOptions,
        ) Error!StreamResult {
            const complete = (try decodeStreamFromCheckpoint(source, destination, workspace, options, .{ .format = options.format }, null, null)).checkpoint;
            return .{
                .decoded_len = complete.decoded_len,
                .stream_end_offset = complete.compressed_offset,
                .data_frames = try count.toLocal(complete.data_frames),
                .skippable_frames = try count.toLocal(complete.skippable_frames),
                .skippable_bytes = complete.skippable_bytes,
            };
        }

        /// Resume at a trusted complete-element checkpoint from the same
        /// source. Pass null for a fresh stream. On failure, only the complete
        /// frame prefix is kept when retrying; the remaining bytes are replayed.
        pub fn decodeStreamIntoWithProgress(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            options: StreamOptions,
            checkpoint: ?StreamCheckpoint,
        ) StreamOutcome {
            return decodeStreamIntoOutcome(source, destination, workspace, options, checkpoint, null);
        }

        /// Stage each complete frame in separate caller-owned scratch before
        /// publishing. A failed frame never changes its destination bytes.
        pub fn decodeVerifiedStreamIntoWithProgress(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            frame_scratch: []u8,
            options: StreamOptions,
            checkpoint: ?StreamCheckpoint,
        ) StreamOutcome {
            return decodeStreamIntoOutcome(source, destination, workspace, options, checkpoint, frame_scratch);
        }

        fn decodeStreamIntoOutcome(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            options: StreamOptions,
            checkpoint: ?StreamCheckpoint,
            frame_scratch: ?[]u8,
        ) StreamOutcome {
            const start = checkpoint orelse StreamCheckpoint{ .format = options.format };
            var observation: StreamObservation = .{ .progress = .{ .checkpoint = start } };
            const complete = decodeStreamFromCheckpoint(source, destination, workspace, options, start, &observation, frame_scratch) catch |err|
                return .{ .failed = .{ .err = err, .progress = observation.progress, .frame = observation.frame } };
            return .{ .complete = complete };
        }

        fn decodeStreamFromCheckpoint(
            source: byte_source.Source,
            destination: []u8,
            workspace: Workspace,
            options: StreamOptions,
            start: StreamCheckpoint,
            observation: ?*StreamObservation,
            frame_scratch: ?[]u8,
        ) Error!StreamProgress {
            var progress: StreamProgress = .{ .checkpoint = start };
            errdefer if (observation) |observed| {
                observed.progress = progress;
            };
            try block_limit.validate(options.max_block_size);
            try output_alias.validateOperation(destination, workspace, options);
            if (frame_scratch) |scratch| {
                if (options.ignore_checksum) return error.InvalidBlockPlan;
                try output_alias.validateRegions(scratch, &.{destination});
                try output_alias.validateOperation(scratch, workspace, options);
            }
            if (start.format != options.format) return error.InvalidBlockPlan;
            if (start.compressed_offset > source.len) return error.RangeOutOfBounds;
            _ = try remainingCap(start.decoded_len, options.total_decoded_max);
            const remaining_frames = try stream_progress.remainingFrames(start, options.max_frames);
            const remaining_skippable_bytes = try remainingCap(start.skippable_bytes, options.max_skippable_bytes);
            const range = try source_input.Range.init(source, start.compressed_offset, source.len - start.compressed_offset);
            var cursor = stream_cursor.Cursor.initWithLimits(range, options.format, .{
                .max_frames = remaining_frames,
                .max_skippable_bytes = remaining_skippable_bytes,
            });
            while (true) {
                if (observation) |observed| observed.frame = null;
                const element = (try cursor.next()) orelse break;
                const admitted: union(enum) { current: Parsed, legacy: source_frame.LegacyFrameLayout } = switch (element) {
                    .skippable => {
                        try count.advance(&progress.checkpoint.skippable_frames, 1);
                        progress.checkpoint.skippable_bytes = start.skippable_bytes + cursor.skippable_bytes;
                        progress.checkpoint.compressed_offset = cursor.offset();
                        continue;
                    },
                    .data => |frame| blk: {
                        if (observation) |observed| observed.frame = frameInfo(frame);
                        break :blk .{ .current = try admitFrame(frame, options) };
                    },
                    .legacy => |frame| blk: {
                        if (observation) |observed| observed.frame = legacyAsDataFrameInfo(frame);
                        break :blk .{ .legacy = frame };
                    },
                };
                {
                    const cap = try remainingCap(progress.checkpoint.decoded_len, options.total_decoded_max);
                    const frame_options = frameOptions(options, @min(options.frame_decoded_max, cap));
                    const offered = destination[progress.output_written..];
                    const frame_destination = if (frame_scratch) |scratch|
                        scratch[0..@min(scratch.len, offered.len)]
                    else
                        offered;
                    if (frame_scratch != null) {
                        // Only a frame of 0.7 must decode to the size it declares.
                        const declared: ?u64 = switch (admitted) {
                            .current => |parsed| parsed.frame.header.content_size,
                            .legacy => |frame| if (frame.version == .v07) frame.header.content_size else null,
                        };
                        if (declared) |expected| {
                            if (expected > frame_options.frame_decoded_max) return error.OutputLimitExceeded;
                            if (expected > frame_destination.len) return error.OutputTooSmall;
                        }
                    }
                    var partial: usize = 0;
                    const partial_ptr: ?*usize = if (observation != null and frame_scratch == null) &partial else null;
                    const result = switch (admitted) {
                        .current => |parsed| decodeFrameIntoObserved(parsed, frame_destination, workspace, frame_options, partial_ptr),
                        .legacy => |frame| decodeLegacyFrameIntoObserved(frame, frame_destination, workspace, frame_options, partial_ptr),
                    } catch |err| {
                        progress.output_written += partial;
                        return err;
                    };
                    const len = try count.toLocal(result.decoded_len);
                    if (frame_scratch == null) progress.output_written += len;
                    const decoded = try count.add(progress.checkpoint.decoded_len, result.decoded_len);
                    const frames = try count.add(progress.checkpoint.data_frames, 1);
                    try cursor.finishData(result.frame_end_offset);
                    if (frame_scratch != null) {
                        @memcpy(offered[0..len], frame_destination[0..len]);
                        progress.output_written += len;
                    }
                    progress.checkpoint.decoded_len = decoded;
                    progress.checkpoint.data_frames = frames;
                    progress.complete_output_written = progress.output_written;
                }
                progress.checkpoint.compressed_offset = cursor.offset();
            }
            return progress;
        }

        pub fn decodeStreamAppend(
            allocator: std.mem.Allocator,
            source: byte_source.Source,
            workspace: Workspace,
            out: *std.ArrayList(u8),
            options: StreamOptions,
        ) Error!StreamResult {
            try block_limit.validate(options.max_block_size);
            try validateAppend(out, workspace, options);
            const range = try streamRange(source);
            var cursor = stream_cursor.Cursor.initWithLimits(range, options.format, .{
                .max_frames = options.max_frames,
                .max_skippable_bytes = options.max_skippable_bytes,
            });
            var total: Count = 0;
            var data_frames: usize = 0;
            var skippable_frames: usize = 0;
            while (try cursor.next()) |element| {
                switch (element) {
                    .skippable => skippable_frames += 1,
                    .data => |frame| {
                        const parsed = try admitFrame(frame, options);
                        const cap = try remainingCap(
                            total,
                            options.total_decoded_max,
                        );
                        const result = try decodeFrameAppend(
                            parsed,
                            allocator,
                            out,
                            workspace,
                            frameOptions(
                                options,
                                @min(options.frame_decoded_max, cap),
                            ),
                        );
                        total = try count.add(total, result.decoded_len);
                        data_frames += 1;
                        try cursor.finishData(result.frame_end_offset);
                    },
                    .legacy => |frame| {
                        const cap = try remainingCap(total, options.total_decoded_max);
                        const result = try decodeLegacyFrameAppend(
                            frame,
                            allocator,
                            out,
                            workspace,
                            frameOptions(options, @min(options.frame_decoded_max, cap)),
                        );
                        total = try count.add(total, result.decoded_len);
                        data_frames += 1;
                        try cursor.finishData(result.frame_end_offset);
                    },
                }
            }
            return .{
                .decoded_len = total,
                .stream_end_offset = cursor.offset(),
                .data_frames = data_frames,
                .skippable_frames = skippable_frames,
                .skippable_bytes = cursor.skippable_bytes,
            };
        }

        pub fn decodeStreamAlloc(
            allocator: std.mem.Allocator,
            source: byte_source.Source,
            workspace: Workspace,
            options: StreamOptions,
        ) Error![]u8 {
            var output: std.ArrayList(u8) = .empty;
            errdefer output.deinit(allocator);
            _ = try decodeStreamAppend(
                allocator,
                source,
                workspace,
                &output,
                options,
            );
            return output.toOwnedSlice(allocator);
        }

        /// Resumable traversal and per-frame decoding of a source-backed
        /// stream. A data element remains pending until `decodeInto`,
        /// `inspectPending` or `skipData` publishes its exact end, so callers
        /// can decode a large concatenated stream frame by frame into a
        /// reusable destination. Skippable payloads are never read.
        pub const Cursor = struct {
            pub const Limits = stream_cursor.Limits;
            inner: stream_cursor.Cursor,
            pending_frame: ?source_frame.DataFrameLayout = null,
            pending_legacy: ?source_frame.LegacyFrameLayout = null,
            total_decoded: Count = 0,

            const PendingFrame = source_frame.DataHeader;

            fn pendingFrame(self: *const Cursor) ?PendingFrame {
                if (self.pending_frame) |frame| return .{ .data = frame };
                if (self.pending_legacy) |frame| return .{ .legacy = frame };
                return null;
            }

            pub fn init(
                source: byte_source.Source,
                format: stream_cursor.FrameFormat,
            ) Error!Cursor {
                return initWithLimits(source, format, .{});
            }

            /// Limit the combined number of data and skippable frames returned
            /// by `next`. Options passed to pending-frame actions do not change
            /// this traversal limit or count a frame again.
            pub fn initWithFrameLimit(
                source: byte_source.Source,
                format: stream_cursor.FrameFormat,
                max_frames: Count,
            ) Error!Cursor {
                return initWithLimits(source, format, .{ .max_frames = max_frames });
            }

            /// Set the traversal budgets for the combined frame count and
            /// cumulative skippable payload bytes.
            pub fn initWithLimits(source: byte_source.Source, format: stream_cursor.FrameFormat, limits: Limits) Error!Cursor {
                return .{ .inner = stream_cursor.Cursor.initWithLimits(try streamRange(source), format, limits) };
            }

            pub fn skippableBytes(self: *const Cursor) Count {
                return self.inner.skippable_bytes;
            }

            /// Parse the next element header. Data frames stay pending until a
            /// completion method runs; skippable frames advance immediately
            /// and expose their checked payload range without reading it. An
            /// excess valid header returns `OutputLimitExceeded` without
            /// changing the current offset or pending state.
            pub fn next(self: *Cursor) Error!?StreamElement {
                if (self.pending_frame != null or self.pending_legacy != null) return error.InvalidStreamState;
                const element = (try self.inner.next()) orelse return null;
                switch (element) {
                    .legacy => |frame| {
                        self.pending_legacy = frame;
                        return .{ .legacy = legacyFrameInfo(frame) };
                    },
                    .skippable => |frame| return .{ .skippable = .{
                        .offset = frame.frame_range.offset,
                        .skippable_id = frame.skippable_id,
                        .payload_offset = frame.payload.offset,
                        .payload_len = frame.payload.len,
                        .next_offset = frame.next_element_offset,
                    } },
                    .data => |frame| {
                        self.pending_frame = frame;
                        return .{ .data = frameInfo(frame) };
                    },
                }
            }

            /// Decode the pending data frame into caller-owned destination and
            /// publish its exact end. The cursor keeps the cumulative decoded
            /// total and applies `total_decoded_max` across calls.
            pub fn decodeInto(
                self: *Cursor,
                destination: []u8,
                workspace: Workspace,
                options: StreamOptions,
            ) Error!Result {
                const frame: PendingFrame = self.pendingFrame() orelse return error.InvalidStreamState;
                try block_limit.validate(options.max_block_size);
                try output_alias.validateOperation(destination, workspace, options);
                try output_alias.validateRegions(std.mem.asBytes(self), &.{
                    destination,
                    workspace.history,
                    workspace.staging,
                    workspace.literal_page,
                    workspace.sequence_page,
                    workspace.legacy,
                });
                try output_alias.validateOptions(std.mem.asBytes(self), options);
                const cap = try remainingCap(
                    self.total_decoded,
                    options.total_decoded_max,
                );
                const frame_options = frameOptions(
                    options,
                    @min(options.frame_decoded_max, cap),
                );
                const result = try decodeFrameInto(frame, destination, workspace, frame_options);
                const next_total = try count.add(
                    self.total_decoded,
                    result.decoded_len,
                );
                try self.inner.finishData(result.frame_end_offset);
                self.total_decoded = next_total;
                self.pending_frame = null;
                self.pending_legacy = null;
                return result;
            }

            /// Walk the pending data frame's block headers without decoding
            /// entropy, enforce the window, declared block sizes and frame
            /// decoded cap, and publish its exact end. Dictionary identity is checked;
            /// no bytes are added to the cursor's cumulative decoded count.
            pub fn inspectPending(
                self: *Cursor,
                options: StreamOptions,
            ) Error!FrameInfo {
                const frame: PendingFrame = self.pendingFrame() orelse return error.InvalidStreamState;
                try block_limit.validate(options.max_block_size);
                const inspected = try inspectData(frame, options);
                try self.inner.finishData(inspected.info.frame_end_offset);
                self.pending_frame = null;
                self.pending_legacy = null;
                return inspected.info;
            }

            /// Advance past the pending data frame without decoding it or
            /// requiring dictionary content. Block headers are still
            /// range-checked and the exact end is published; the window and
            /// block and decoded caps do not apply because no history or output is used.
            pub fn skipData(
                self: *Cursor,
                _: StreamOptions,
            ) Error!FrameInfo {
                const frame: PendingFrame = self.pendingFrame() orelse return error.InvalidStreamState;
                const inspected = switch (frame) {
                    .data => |data| try inspectFrameLayout(data, std.math.maxInt(Count), block_limit.maximum),
                    .legacy => |legacy| try inspectLegacyFrameLayout(legacy, std.math.maxInt(Count), block_limit.maximum),
                };
                try self.inner.finishData(inspected.info.frame_end_offset);
                self.pending_frame = null;
                self.pending_legacy = null;
                return inspected.info;
            }

            /// Cumulative bytes published by successful `decodeInto` calls.
            pub fn totalDecoded(self: *const Cursor) Count {
                return self.total_decoded;
            }

            /// Offset of the next element header, or of the pending data
            /// frame's start.
            pub fn offset(self: *const Cursor) u64 {
                return self.inner.offset();
            }

            pub fn pending(self: *const Cursor) bool {
                return self.pending_frame != null or self.pending_legacy != null;
            }
        };
    };
}
