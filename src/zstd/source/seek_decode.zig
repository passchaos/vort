//! Verified plaintext range reads over the terminal Zstd seek table.
const std = @import("std");
const history_workspace = @import("../decode/history_workspace.zig");
const block_limit = @import("../frame/block_limit.zig");
const seekable = @import("../seekable.zig");
const frame = @import("frame.zig");
const Range = @import("input.zig").Range;
const output_alias = @import("output_alias.zig");
const minimum_page_len = @import("reverse_bit_reader.zig").minimum_page_len;
const seek_table = @import("seek_table.zig");
const Error = @import("decode_api.zig").Error;

pub const RangeProgress = struct {
    /// Verified plaintext published to the caller's output prefix.
    output_written: usize = 0,
    /// The requested offset plus `output_written`, including on rejection.
    next_decoded_offset: u64,
    /// Selected data frames whose intersections have been published.
    frames_committed: usize = 0,
};

pub const RangeOutcome = union(enum) {
    complete: RangeProgress,
    failed: Failure,

    pub const Failure = struct {
        err: Error,
        progress: RangeProgress,
        /// Null when the range or buffers were rejected before frame execution.
        frame: ?Frame,
    };

    pub const Frame = struct {
        frame_index: u32,
        compressed_offset: u64,
        /// The encoded ID, including 0, or null before header validation.
        dictionary_id: ?u32,
    };
};

const RangeObservation = struct {
    progress: RangeProgress,
    failed_frame: ?RangeOutcome.Frame = null,
};

const Selection = struct {
    entry: seekable.Entry,
    /// Offsets within the entry's decoded data.
    start: u64,
    end: u64,

    fn len(self: Selection) error{IntegerOverflow}!usize {
        // Only a single frame intersection needs to be locally addressable.
        return std.math.cast(usize, self.end - self.start) orelse error.IntegerOverflow;
    }

    fn frameLayout(self: Selection, table: seek_table.Table) frame.Error!frame.DataHeader {
        const entry = self.entry;
        if (entry.compressed_offset > table.frame_offset or
            entry.compressed_size > table.frame_offset - entry.compressed_offset)
            return error.CorruptFrame;
        const input = try Range.init(table.source, entry.compressed_offset, entry.compressed_size);
        return frame.parseSingleFrameHeader(input, .standard);
    }
};

const Selections = struct {
    entries: []const seekable.Entry,
    position: u64,
    end: u64,

    fn init(index: seek_table.Index, offset: u64, length: u64) seek_table.Error!Selections {
        if (offset > index.decompressed_size or length > index.decompressed_size - offset)
            return error.RangeOutOfBounds;
        if (length == 0) return .{ .entries = &.{}, .position = offset, .end = offset };
        const first = try index.frameIndexForDecompressedOffset(offset);
        if (first >= index.entries.len) return error.CorruptFrame;
        return .{ .entries = index.entries[first..], .position = offset, .end = offset + length };
    }

    fn next(self: *Selections) seekable.Error!?Selection {
        if (self.position == self.end) return null;
        while (self.entries.len != 0) {
            const entry = self.entries[0];
            self.entries = self.entries[1..];
            if (entry.decompressed_size == 0) continue;
            const frame_end = std.math.add(u64, entry.decompressed_offset, entry.decompressed_size) catch
                return error.IntegerOverflow;
            if (self.position < entry.decompressed_offset or self.position >= frame_end)
                return error.CorruptFrame;
            const end = @min(self.end, frame_end);
            const selected: Selection = .{
                .entry = entry,
                .start = self.position - entry.decompressed_offset,
                .end = end - entry.decompressed_offset,
            };
            self.position = end;
            return selected;
        }
        return error.CorruptFrame;
    }

    fn scratchLen(self: Selections, max_frame_size: u64) seekable.Error!usize {
        var selected = self;
        var len: usize = 0;
        while (try selected.next()) |part| {
            if (part.entry.decompressed_size > max_frame_size) return error.OutputLimitExceeded;
            len = @max(len, try part.len());
        }
        return len;
    }
};

pub const Requirements = struct {
    history: usize = 0,
    staging: usize = 0,
    literal_page: usize = 0,
    sequence_page: usize = 0,
    /// Legacy executor storage aligned to `SourceFrameLegacyWorkspaceAlignment`.
    legacy: usize = 0,
    /// Largest selected intersection, not the largest full decoded frame.
    range_scratch: usize = 0,
};

pub fn Facade(comptime Decode: type) type {
    return struct {
        pub const Options = struct {
            /// ID-less binding or fallback when the catalog does not contain a declared ID.
            dictionary: @FieldType(Decode.Options, "dictionary") = null,
            dictionary_set: @FieldType(Decode.Options, "dictionary_set") = null,
            /// Caps each complete selected frame, even for a one-byte range.
            frame_decoded_max: u64 = std.math.maxInt(u64),
            /// Caps the advertised window, or the indexed size for legacy frames without a window.
            max_window_size: u64 = std.math.maxInt(u64),
            /// Maximum serialized or regenerated block bytes (1 through 128 KiB).
            max_block_size: usize = block_limit.maximum,
        };

        pub const WriteError = Error || std.Io.Writer.Error;

        /// Read only selected data-frame headers to size a reusable decode workspace.
        pub fn requirements(index: seek_table.Index, offset: u64, length: usize, options: Options) Error!Requirements {
            return requirementsWide(index, offset, length, options);
        }

        /// Size workspace for a range that does not need to fit one local slice.
        pub fn requirementsWide(index: seek_table.Index, offset: u64, length: u64, options: Options) Error!Requirements {
            try block_limit.validate(options.max_block_size);
            var selections = try Selections.init(index, offset, length);
            const scratch_len = try selections.scratchLen(options.frame_decoded_max);
            if (length == 0) return .{};
            const frame_options = frameOptions(options);
            var needed: Requirements = .{ .range_scratch = scratch_len };
            while (try selections.next()) |part| {
                switch (try part.frameLayout(index.table)) {
                    .data => |layout| {
                        const parsed = try admit(part, layout, frame_options);
                        needed.staging = @max(needed.staging, @min(layout.header.block_size_max, options.max_block_size));
                        needed.history = @max(needed.history, try history_workspace.requiredLen(
                            layout.header.window_size,
                            parsed.dictionary_content.len,
                        ));
                        needed.literal_page = minimum_page_len;
                        needed.sequence_page = minimum_page_len;
                    },
                    .legacy => |layout| {
                        const window = try legacyWindow(part, layout, frame_options);
                        const dictionary = try Decode.admitLegacyFrame(layout, frame_options);
                        needed.staging = @max(needed.staging, options.max_block_size + 3);
                        needed.history = @max(needed.history, try history_workspace.requiredLen(
                            window,
                            if (dictionary) |value| value.content.len else 0,
                        ));
                        needed.legacy = Decode.legacyWorkspaceLen();
                    },
                }
            }
            return needed;
        }

        /// Verify each selected frame before writing its requested intersection.
        /// Does not flush the writer. A later failure can leave an output prefix.
        pub fn decodeToWriter(
            index: seek_table.Index,
            offset: u64,
            length: u64,
            writer: *std.Io.Writer,
            workspace: Decode.Workspace,
            range_scratch: []u8,
            options: Options,
        ) WriteError!u64 {
            try block_limit.validate(options.max_block_size);
            var selections = try Selections.init(index, offset, length);
            if (length == 0) return 0;
            const scratch_len = try selections.scratchLen(options.frame_decoded_max);
            if (range_scratch.len < scratch_len) return error.OutputTooSmall;
            try validateBuffers(index, writer.buffer, workspace, range_scratch, options);
            const writer_state = std.mem.asBytes(writer);
            try output_alias.validateRegions(writer_state, &.{ writer.buffer, std.mem.sliceAsBytes(index.entries), range_scratch });
            try output_alias.validateWorkspace(writer_state, workspace);
            try output_alias.validateOptions(writer_state, options);

            const frame_options = frameOptions(options);
            while (try selections.next()) |part| {
                const scratch = range_scratch[0..try part.len()];
                try decodeSelection(index.table, part, workspace, scratch, frame_options, null);
                try writer.writeAll(scratch);
            }
            return length;
        }

        /// Decode exactly output.len plaintext bytes. Each intersecting frame
        /// is verified in full; only its requested slice is staged for publication.
        pub fn decodeInto(
            index: seek_table.Index,
            offset: u64,
            output: []u8,
            workspace: Decode.Workspace,
            range_scratch: []u8,
            options: Options,
        ) Error!usize {
            return decodeIntoObserved(index, offset, output, workspace, range_scratch, options, null);
        }

        /// Report the exact published prefix on success or failure. Retry a
        /// refused frame at `next_decoded_offset` with the unwritten output.
        pub fn decodeIntoWithProgress(
            index: seek_table.Index,
            offset: u64,
            output: []u8,
            workspace: Decode.Workspace,
            range_scratch: []u8,
            options: Options,
        ) RangeOutcome {
            var observation: RangeObservation = .{ .progress = .{ .next_decoded_offset = offset } };
            _ = decodeIntoObserved(index, offset, output, workspace, range_scratch, options, &observation) catch |err|
                return .{ .failed = .{ .err = err, .progress = observation.progress, .frame = observation.failed_frame } };
            return .{ .complete = observation.progress };
        }

        fn decodeIntoObserved(
            index: seek_table.Index,
            offset: u64,
            output: []u8,
            workspace: Decode.Workspace,
            range_scratch: []u8,
            options: Options,
            observation: ?*RangeObservation,
        ) Error!usize {
            try block_limit.validate(options.max_block_size);
            var selections = try Selections.init(index, offset, output.len);
            if (output.len == 0) return 0;
            const scratch_len = try selections.scratchLen(options.frame_decoded_max);
            if (range_scratch.len < scratch_len) return error.OutputTooSmall;
            try validateBuffers(index, output, workspace, range_scratch, options);

            const frame_options = frameOptions(options);
            var written: usize = 0;
            while (try selections.next()) |part| {
                const scratch = range_scratch[0..try part.len()];
                var dictionary_id: ?u32 = null;
                decodeSelection(index.table, part, workspace, scratch, frame_options, if (observation != null) &dictionary_id else null) catch |err| {
                    if (observation) |observed| observed.failed_frame = .{
                        .frame_index = part.entry.frame_index,
                        .compressed_offset = part.entry.compressed_offset,
                        .dictionary_id = dictionary_id,
                    };
                    return err;
                };
                @memcpy(output[written..][0..scratch.len], scratch);
                written += scratch.len;
                if (observation) |observed| {
                    observed.progress.output_written = written;
                    observed.progress.next_decoded_offset = offset + written;
                    observed.progress.frames_committed += 1;
                }
            }
            return written;
        }

        fn validateBuffers(
            index: seek_table.Index,
            output: []u8,
            workspace: Decode.Workspace,
            scratch: []u8,
            options: Options,
        ) Error!void {
            const entries = std.mem.sliceAsBytes(index.entries);
            try output_alias.validateRegions(entries, &.{ output, scratch });
            try output_alias.validateWorkspace(entries, workspace);
            try output_alias.validateOperation(output, workspace, options);
            try output_alias.validateRegions(output, &.{scratch});
            try output_alias.validateWorkspace(scratch, workspace);
            try output_alias.validateOptions(scratch, options);
        }

        fn frameOptions(options: Options) Decode.Options {
            return .{
                .dictionary = options.dictionary,
                .dictionary_set = options.dictionary_set,
                .max_window_size = options.max_window_size,
                .max_block_size = options.max_block_size,
            };
        }

        fn admit(part: Selection, layout: frame.DataFrameLayout, options: Decode.Options) Error!Decode.Parsed {
            if (layout.header.window_size > options.max_window_size) return error.OutputLimitExceeded;
            if (layout.header.content_size) |size| {
                if (size != part.entry.decompressed_size) return error.SizeMismatch;
            }
            return Decode.admitFrame(layout, options);
        }

        fn legacyWindow(part: Selection, layout: frame.LegacyFrameLayout, options: Decode.Options) Error!u64 {
            const window = layout.header.window_size orelse part.entry.decompressed_size;
            if (window > options.max_window_size) return error.OutputLimitExceeded;
            // The v0.6 content size is a hint. Only v0.7 requires equality.
            if (layout.version == .v07) {
                if (layout.header.content_size) |size| {
                    if (size != part.entry.decompressed_size) return error.SizeMismatch;
                }
            }
            return window;
        }

        fn decodeSelection(
            table: seek_table.Table,
            part: Selection,
            workspace: Decode.Workspace,
            scratch: []u8,
            options: Decode.Options,
            dictionary_id: ?*?u32,
        ) Error!void {
            var history: history_workspace.Binding = undefined;
            switch (try part.frameLayout(table)) {
                .data => |layout| {
                    if (dictionary_id) |id| id.* = layout.header.dictionary_id;
                    const parsed = try admit(part, layout, options);
                    var state: Decode.FrameState = undefined;
                    var executor = try Decode.openFrame(parsed, workspace, options, .{ .container = .{
                        .decoded_size = part.entry.decompressed_size,
                        .collect_content_checksum = part.entry.checksum != null,
                    } }, &history, &state);
                    try drainSelection(part, scratch, &executor, try layout.available.end());
                },
                .legacy => |layout| {
                    if (dictionary_id) |id| id.* = layout.header.dictionary_id;
                    const window = try legacyWindow(part, layout, options);
                    var frame_workspace = workspace;
                    if (layout.header.window_size == null) {
                        const len = try history_workspace.requiredLen(window, 0);
                        if (workspace.history.len < len) return error.OutputTooSmall;
                        frame_workspace.history = workspace.history[0..len];
                    }
                    var executor = try Decode.openLegacyFrame(layout, frame_workspace, options, &history);
                    try drainSelection(part, scratch, &executor, try layout.available.end());
                },
            }
        }

        fn drainSelection(part: Selection, scratch: []u8, executor: anytype, expected_end: u64) Error!void {
            var copied: usize = 0;
            const frame_decoded = while (true) {
                const snapshot = executor.snapshot();
                if (snapshot.frame_decoded > part.entry.decompressed_size) return error.SizeMismatch;
                switch (snapshot.phase) {
                    .done => break snapshot.frame_decoded,
                    .drain => {
                        const bytes = try executor.committedBytes();
                        const block_start = snapshot.frame_decoded - bytes.len;
                        const start = @max(part.start, block_start);
                        const end = @min(part.end, snapshot.frame_decoded);
                        if (end > start) {
                            const block_offset: usize = @intCast(start - block_start);
                            const len: usize = @intCast(end - start);
                            @memcpy(scratch[copied..][0..len], bytes[block_offset..][0..len]);
                            copied += len;
                        }
                        try executor.discardCommittedBlock();
                    },
                    else => try executor.execute(),
                }
            };
            if (frame_decoded != part.entry.decompressed_size or copied != scratch.len or
                try executor.frameEndOffset() != expected_end)
                return error.SizeMismatch;
            if (part.entry.checksum) |expected| {
                if (try executor.frameContentChecksum() != expected) return error.ChecksumMismatch;
            }
        }
    };
}
