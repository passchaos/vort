//! Upstream multiblock frames exercise dictionary changes independently of
//! Vort's encoder. Never infer a member boundary from .done alone.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libzstd_runtime.zig").Runtime;
const reference_stream = @import("dictionary_rotation_reference.zig");
const Z = vort.zstd;
const Decoder = Z.NativeIncrementalFrameDecoder;
const SourceDecoder = Z.SourceSinkDecoder;
const Dictionary = Z.NativeDictionary;
const Set = Z.NativeDictionarySet;

const rotation = [_]usize{ 0, 1, 1, 0 };
const markers = [_][]const u8{ "leading marker", "between dictionaries" };
const window = 128 * 1024;
const canary: u8 = 0xa5;

pub const Receipt = struct {
    frames: usize,
    blocks: usize,
    requests: usize,
    plaintext: usize,
    admission_retries: usize,
    reference_boundaries: usize,
    source_budget_replays: usize,
    source_binding_boundaries: usize,
    source_dictionary_requests: usize,
    source_skips: usize,
};
const Member = struct { start: usize, header_end: usize, end: usize, output_end: usize };
const Progress = struct { read: usize = 0, written: usize = 0 };
const Mode = enum { catalog, stopped_recovery, rolling_recovery, admission_recovery };
const SourceReceipt = struct {
    budget_replays: usize,
    binding_boundaries: usize = 0,
    dictionary_requests: usize = 0,
    skips: usize = 0,
};
const SourceBindingMode = enum { replace, provide };
const SourceRecovery = enum { none, replace_catalog, provide_catalog, provide_dictionary };

fn require(ok: bool) !void {
    if (!ok) return error.DictionaryRotationMismatch;
}

pub fn verify(a: std.mem.Allocator, ref: Runtime, serialized: [2][]const u8) !Receipt {
    const dictionaries = [2]Dictionary{
        (try Dictionary.initFromStandardDictionary(serialized[0])).dictionary,
        (try Dictionary.initFromStandardDictionary(serialized[1])).dictionary,
    };
    const set = try Set.initChecked(&dictionaries);
    const partial = try Set.initChecked(dictionaries[0..1]);
    try require(dictionaries[0].id != dictionaries[1].id and
        !std.mem.eql(u8, dictionaries[0].content, dictionaries[1].content));

    var wire: std.ArrayList(u8) = .empty;
    defer wire.deinit(a);
    var plain: std.ArrayList(u8) = .empty;
    defer plain.deinit(a);
    var members: [rotation.len]Member = undefined;
    var boundaries: [rotation.len + markers.len]reference_stream.Boundary = undefined;
    var boundary_count: usize = 0;
    var blocks: usize = 0;
    for (rotation, 0..) |which, i| {
        if (i < markers.len) {
            try Z.encodeSkippableFrameAppend(a, &wire, @intCast(3 + i), markers[i]);
            boundaries[boundary_count] = .{ .input_end = wire.items.len, .output_end = plain.items.len };
            boundary_count += 1;
        }
        const dict = dictionaries[which];
        const seed = dict.content[dict.content.len - @min(dict.content.len, 2048) ..];
        try require(seed.len != 0);
        const data = try plain.addManyAsSlice(a, window + 8193 + i * 701);
        for (data, 0..) |*byte, j| byte.* = seed[j % seed.len];
        data[data.len - 1] = @intCast(i);
        const frame = try ref.encodeAdvancedWithDictAlloc(a, data, .{
            .window_log = 17,
            .content_size = i % 2 == 0,
            .checksum = true,
        }, serialized[which]);
        defer a.free(frame);
        const header = try Z.inspectNativeFrameHeader(frame);
        try require(header.dictionary_id == dict.id and header.has_checksum and
            header.window_size <= window and (header.content_size != null) == (i % 2 == 0));
        const first = try Z.inspectNativeFrameFirstBlock(frame);
        try require(!first.last and first.block_type == .compressed);
        var block = first;
        blocks += 1;
        while (!block.last) {
            block = try Z.inspectNativeFrameBlockAt(frame, block.next_header_offset);
            blocks += 1;
        }
        try require(block.next_header_offset + 4 == frame.len);

        const output = try a.alloc(u8, data.len);
        defer a.free(output);
        try ref.decodeUsingDict(frame, output, serialized[which]);
        try require(std.mem.eql(u8, data, output));
        // Rewrite only the other valid dictionary's ID to rule out a refusal
        // caused solely by the frame header's ID check.
        const other = try a.dupe(u8, serialized[1 - which]);
        defer a.free(other);
        std.mem.writeInt(u32, other[4..8], dict.id, .little);
        if (ref.decodeUsingDict(frame, output, other)) |_| {
            try require(!std.mem.eql(u8, data, output));
        } else |err| if (err != error.ReferenceDecodeFailed and err != error.SizeMismatch) return err;

        members[i] = .{
            .start = wire.items.len,
            .header_end = wire.items.len + header.payload_offset,
            .end = wire.items.len + frame.len,
            .output_end = plain.items.len,
        };
        try wire.appendSlice(a, frame);
        boundaries[boundary_count] = .{ .input_end = wire.items.len, .output_end = plain.items.len };
        boundary_count += 1;
    }

    try require(boundary_count == boundaries.len);
    const reference_boundaries = try reference_stream.verify(ref, serialized, wire.items, plain.items, &boundaries);
    var requests: usize = 0;
    const policies = [_]vort.CompressedInputPolicy{ .block_stream, .prevalidated_frame };
    for (policies) |policy| {
        requests += try incremental(a, wire.items, plain.items, &members, dictionaries, set, policy, .catalog);
        requests += try incremental(a, wire.items, plain.items, &members, dictionaries, partial, policy, .stopped_recovery);
        requests += try incremental(a, wire.items, plain.items, &members, dictionaries, partial, policy, .rolling_recovery);
        try require(try incremental(a, wire.items, plain.items, &members, dictionaries, partial, policy, .admission_recovery) == 2);
    }
    const source_receipt = try source(a, wire.items, plain.items, &members, &boundaries, dictionaries, set, partial);
    return .{
        .frames = members.len,
        .blocks = blocks,
        .requests = requests,
        .plaintext = plain.items.len,
        .admission_retries = 2 * policies.len,
        .reference_boundaries = reference_boundaries,
        .source_budget_replays = source_receipt.budget_replays,
        .source_binding_boundaries = source_receipt.binding_boundaries,
        .source_dictionary_requests = source_receipt.dictionary_requests,
        .source_skips = source_receipt.skips,
    };
}

fn compareStep(progress: *Progress, step: vort.Progress, input: []const u8, offered: usize, scratch: []const u8, plain: []const u8) !void {
    try require(step.input_read <= input.len and step.output_written <= offered and
        step.output_written <= plain.len - progress.written);
    try require(std.mem.allEqual(u8, scratch[step.output_written..], canary) and
        std.mem.eql(u8, scratch[0..step.output_written], plain[progress.written..][0..step.output_written]));
    progress.read += step.input_read;
    progress.written += step.output_written;
}

fn incremental(a: std.mem.Allocator, wire: []const u8, plain: []const u8, members: []const Member, dictionaries: [2]Dictionary, set: Set, policy: vort.CompressedInputPolicy, mode: Mode) !usize {
    const stopped = mode == .stopped_recovery;
    const admission = mode == .admission_recovery;
    const read_ahead = (mode == .rolling_recovery or admission) and policy == .prevalidated_frame;
    const fragment: usize = if (read_ahead) wire.len else if (policy == .block_stream) 1 else 23;
    var events: [markers.len]Decoder.SkippableEvent = undefined;
    var capture: [(markers[0].len + markers[1].len)]u8 = @splat(canary);
    var decoder = Decoder.initWithDictionarySetAndOptions(a, set, .{
        .input_policy = policy,
        .stop_after_first_frame = stopped,
        .expected_output_len = plain.len,
        .max_frames = if (admission) 2 else rotation.len + markers.len,
        .max_skippable_bytes = if (admission) capture.len - 1 else std.math.maxInt(vort.StreamCount),
        .retry_frame_admission_limits = admission,
        .skippable_events = &events,
        .skippable_output = &capture,
    });
    defer decoder.deinit();
    var progress: Progress = .{};
    var requests: usize = 0;
    var admission_retries: usize = 0;
    var member: usize = 0;
    while (true) {
        const boundary = if (stopped) members[member].end else wire.len;
        const input = wire[progress.read..][0..@min(fragment, boundary - progress.read)];
        const offered: usize = 113;
        var scratch: [offered + 16]u8 = @splat(canary);
        const step = decoder.step(input, scratch[0..offered]) catch |err| {
            if (err == error.OutputLimitExceeded and admission) {
                const snap = decoder.snapshot();
                try compareStep(&progress, snap.last_step_progress, input, offered, &scratch, plain);
                const marker_offset = members[1].start - markers[1].len - 8;
                try require(snap.frame_admission_paused and snap.frame_admission_offset == marker_offset and
                    snap.skippable_event_count == 1 and snap.skippable_total == markers[0].len and
                    progress.written == members[0].output_end and
                    std.mem.allEqual(u8, capture[markers[0].len..], canary));
                switch (admission_retries) {
                    0 => try decoder.retryFrameAdmission(.{ .max_frames = rotation.len + markers.len }),
                    1 => try decoder.retryFrameAdmission(.{ .max_skippable_bytes = capture.len }),
                    else => return error.DictionaryRotationMismatch,
                }
                admission_retries += 1;
                continue;
            }
            if (err != error.NeedDictionary or mode == .catalog) return err;
            const snap = decoder.snapshot();
            const pending: usize = @intCast(snap.data_frame_count);
            try require(pending != 0 and pending < members.len and rotation[pending] == 1 and (!stopped or pending == member));
            try compareStep(&progress, snap.last_step_progress, input, offered, &scratch, plain);
            const header_end = members[pending].header_end;
            try require((if (read_ahead) progress.read > header_end else progress.read == header_end) and
                progress.written == members[pending - 1].output_end and decoder.requiredDictionaryId() == dictionaries[1].id);
            if (decoder.provideDictionary(dictionaries[0])) |_| return error.DictionaryRotationMismatch else |wrong| {
                if (wrong != error.DictionaryMismatch) return wrong;
            }
            try require(decoder.requiredDictionaryId() == dictionaries[1].id and decoder.snapshot().input_received == progress.read and
                decoder.snapshot().output_written == progress.written);
            try decoder.provideDictionary(dictionaries[1]);
            requests += 1;
            continue;
        };
        try compareStep(&progress, step.progress, input, offered, &scratch, plain);
        if (step.status == .done and stopped) {
            try require(progress.read == boundary and progress.written == members[member].output_end and
                decoder.snapshot().data_frame_count == member + 1);
            member += 1;
            if (member == members.len) break;
            try decoder.nextStream();
            continue;
        }
        if (!stopped and progress.read == wire.len and step.status != .need_output) break;
        try require(step.progress.input_read != 0 or step.progress.output_written != 0);
    }
    try decoder.finish();
    const snap = decoder.snapshot();
    try require(progress.read == wire.len and progress.written == plain.len and snap.input_received == wire.len and
        snap.output_written == plain.len and snap.data_frame_count == members.len and snap.skippable_event_count == markers.len and
        snap.skippable_total == capture.len and requests == @as(usize, if (mode == .catalog) 0 else 2) and
        admission_retries == @as(usize, if (admission) 2 else 0));
    try require(std.mem.eql(u8, &capture, markers[0] ++ markers[1]));
    for (events, markers, 0..) |event, marker, i| try require(event.id == 3 + i and event.payload_len == marker.len);
    return requests;
}

fn source(a: std.mem.Allocator, wire: []const u8, plain: []const u8, members: []const Member, boundaries: []const reference_stream.Boundary, dictionaries: [2]Dictionary, set: Set, partial: Set) !SourceReceipt {
    const history = try a.alloc(u8, window + @max(dictionaries[0].content.len, dictionaries[1].content.len));
    defer a.free(history);
    const staging = try a.alloc(u8, window);
    defer a.free(staging);
    var literal: [17]u8 = undefined;
    var sequence: [31]u8 = undefined;
    const workspace: Z.SourceFrameWorkspace = .{ .history = history, .staging = staging, .literal_page = &literal, .sequence_page = &sequence };
    const output = try a.alloc(u8, plain.len + 1);
    defer a.free(output);
    @memset(output, canary);
    var reader = vort.SliceByteSource{ .bytes = wire };
    const view = reader.source();
    const options: Z.SourceStreamDecodeOptions = .{
        .dictionary_set = set,
        .max_frames = rotation.len + markers.len,
        .max_window_size = window,
    };
    const inspected = try Z.inspectSourceStream(view, options);
    try require(inspected.stream_end_offset == wire.len and inspected.total_decoded == null and
        inspected.data_frames == members.len and inspected.skippable_frames == markers.len);
    const result = try Z.decodeSourceStreamInto(view, output, workspace, options);
    try require(result.stream_end_offset == wire.len and result.decoded_len == plain.len and
        result.data_frames == members.len and result.skippable_frames == markers.len and
        std.mem.eql(u8, output[0..plain.len], plain) and output[plain.len] == canary);

    var cursor = try Z.SourceStreamCursor.initWithFrameLimit(view, .standard, options.max_frames);
    var member: usize = 0;
    var skipped: usize = 0;
    var written: usize = 0;
    @memset(output, canary);
    while (try cursor.next()) |element| switch (element) {
        .skippable => |skip| {
            try require(skipped < markers.len and skip.skippable_id == 3 + skipped and
                skip.payload_len == markers[skipped].len and skip.next_offset == members[skipped].start);
            skipped += 1;
        },
        .data => |data| {
            try require(member < members.len and data.offset == members[member].start and data.dictionary_id == dictionaries[rotation[member]].id);
            if (rotation[member] == 1) {
                const missing = cursor.decodeInto(output[written..], workspace, .{ .dictionary_set = partial });
                if (missing) |_| return error.DictionaryRotationMismatch else |err| if (err != error.NeedDictionary) return err;
                try require(cursor.pending() and cursor.offset() == data.offset and cursor.totalDecoded() == written and
                    std.mem.allEqual(u8, output[written..], canary));
            }
            const decoded = try cursor.decodeInto(output[written..], workspace, options);
            written += @intCast(decoded.decoded_len);
            try require(decoded.frame_end_offset == members[member].end and written == members[member].output_end);
            member += 1;
        },
        .legacy => return error.DictionaryRotationUnexpectedLegacyFrame,
    };
    try require(member == members.len and skipped == markers.len and cursor.offset() == wire.len and
        written == plain.len and std.mem.eql(u8, output[0..written], plain) and output[written] == canary);
    var maximum_frame_size: usize = 0;
    var previous_end: usize = 0;
    for (members) |frame| {
        maximum_frame_size = @max(maximum_frame_size, frame.output_end - previous_end);
        previous_end = frame.output_end;
    }
    const frame_scratch = try a.alloc(u8, maximum_frame_size);
    defer a.free(frame_scratch);
    var receipt: SourceReceipt = .{
        .budget_replays = try verifySourceBudget(view, wire, plain, members, workspace, frame_scratch, options, output),
    };
    for ([_]?[]u8{ null, frame_scratch }) |scratch| {
        try verifySourceBindings(a, wire, plain, members, boundaries, dictionaries, workspace, scratch, .replace, &receipt);
        try verifySourceBindings(a, wire, plain, members, boundaries, dictionaries, workspace, scratch, .provide, &receipt);
        receipt.skips += try verifySourceSkips(a, wire, plain, members, boundaries, dictionaries[1].id, partial, workspace, scratch);
    }
    return receipt;
}

// libzstd's multi-DDict trace verifies the bytes and boundaries shared by both
// modes. The guarded random-access Source separately checks Vort's retry contract.
const GuardedSource = struct {
    const HeaderScan = struct { start: usize, next: usize };

    bytes: []const u8,
    first_readable: usize = 0,
    end_readable: usize = 0,
    reads: usize = 0,
    header_scan: ?HeaderScan = null,

    fn source(self: *GuardedSource) Z.ByteSource {
        return .{ .context = self, .len = self.bytes.len, .read_at = readAt, .max_read_size = 23 };
    }

    fn readAt(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *GuardedSource = @ptrCast(@alignCast(raw));
        self.reads += 1;
        if (offset < self.first_readable or offset > self.end_readable or output.len > self.end_readable - offset)
            return error.SourceReadFailed;
        if (self.header_scan) |*scan| {
            if (offset != scan.next or output.len != 3) return error.SourceReadFailed;
            const frame = self.bytes[scan.start..self.end_readable];
            const block = Z.inspectNativeFrameBlockAt(frame, scan.next - scan.start) catch return error.SourceReadFailed;
            scan.next = scan.start + block.next_header_offset;
        }
        @memcpy(output, self.bytes[@intCast(offset)..][0..output.len]);
        return output.len;
    }
};

fn verifySourceSkips(
    a: std.mem.Allocator,
    wire: []const u8,
    plain: []const u8,
    members: []const Member,
    boundaries: []const reference_stream.Boundary,
    missing_id: u32,
    catalog: Set,
    workspace: Z.SourceFrameWorkspace,
    scratch: ?[]u8,
) !usize {
    errdefer std.debug.print("Source dictionary rotation skips failed, verified={}\n", .{scratch != null});
    var reader: GuardedSource = .{ .bytes = wire };
    var sink = vort.BufferByteSink.init(a);
    defer sink.deinit();
    var decoder: SourceDecoder = undefined;
    const options: SourceDecoder.Options = .{ .decode = .{
        .dictionary_set = catalog,
        .max_frames = boundaries.len,
        .max_window_size = window,
    } };
    if (scratch) |frame_scratch| {
        try decoder.initVerified(reader.source(), workspace, frame_scratch, options);
    } else {
        try decoder.init(reader.source(), workspace, options);
    }

    var member: usize = 0;
    var decoded: usize = 0;
    var skipped: usize = 0;
    var skippable: usize = 0;
    var written: usize = 0;
    for (boundaries) |boundary| {
        reader.end_readable = boundary.input_end;
        if (member < members.len and boundary.input_end == members[member].end) {
            const frame = members[member];
            if (rotation[member] == 1) {
                reader.end_readable = frame.header_end;
                try std.testing.expectError(error.NeedDictionary, decoder.pumpNext(sink.sink()));
                try require(decoder.requiredDictionaryId() == missing_id);
                reader.first_readable = frame.header_end;
                reader.end_readable = frame.end;
                reader.header_scan = .{ .start = frame.start, .next = frame.header_end };
                const info = try decoder.skipPendingData();
                try require(info.frame_end_offset == frame.end and info.has_checksum and
                    info.dictionary_id == missing_id and reader.header_scan.?.next == frame.end - 4);
                reader.header_scan = null;
                skipped += 1;
            } else {
                const start = if (member == 0) 0 else members[member - 1].output_end;
                const expected = plain[start..frame.output_end];
                _ = (try decoder.pumpNext(sink.sink())) orelse return error.DictionaryRotationMismatch;
                try std.testing.expectEqualSlices(u8, expected, sink.bytes.items[written..]);
                written += expected.len;
                decoded += 1;
            }
            member += 1;
        } else {
            _ = (try decoder.pumpNext(sink.sink())) orelse return error.DictionaryRotationMismatch;
            skippable += 1;
        }
        const checkpoint = decoder.checkpoint();
        try require(checkpoint.compressed_offset == boundary.input_end and checkpoint.decoded_len == written and
            checkpoint.data_frames == decoded and checkpoint.skipped_data_frames == skipped and checkpoint.skippable_frames == skippable and
            sink.bytes.items.len == written and decoder.requiredDictionaryId() == null);
        reader.first_readable = boundary.input_end;
    }
    try require(member == members.len and skipped == 2 and (try decoder.pumpNext(sink.sink())) == null);
    return skipped;
}

fn verifySourceBindings(
    a: std.mem.Allocator,
    wire: []const u8,
    plain: []const u8,
    members: []const Member,
    boundaries: []const reference_stream.Boundary,
    dictionaries: [2]Dictionary,
    workspace: Z.SourceFrameWorkspace,
    scratch: ?[]u8,
    mode: SourceBindingMode,
    receipt: *SourceReceipt,
) !void {
    errdefer std.debug.print("Source dictionary rotation failed in {s} mode, verified={}\n", .{ @tagName(mode), scratch != null });
    const all = try Set.initChecked(&dictionaries);
    const catalogs = [2]Set{ try Set.initChecked(dictionaries[0..1]), try Set.initChecked(dictionaries[1..2]) };
    const recoveries: [rotation.len]SourceRecovery = switch (mode) {
        .replace => .{ .none, .replace_catalog, .none, .replace_catalog },
        .provide => .{ .none, .provide_catalog, .provide_dictionary, .none },
    };
    var reader: GuardedSource = .{ .bytes = wire };
    var sink = vort.BufferByteSink.init(a);
    defer sink.deinit();
    var decoder: SourceDecoder = undefined;
    const options: SourceDecoder.Options = .{ .decode = .{
        .dictionary_set = if (mode == .replace) all else catalogs[0],
        .max_frames = boundaries.len,
        .max_window_size = window,
    } };
    if (scratch) |frame_scratch| {
        try decoder.initVerified(reader.source(), workspace, frame_scratch, options);
    } else {
        try decoder.init(reader.source(), workspace, options);
    }
    try std.testing.expectError(error.InvalidStreamState, decoder.provideDictionarySet(all));
    try std.testing.expectError(error.InvalidStreamState, decoder.provideDictionary(dictionaries[0]));

    var member: usize = 0;
    for (boundaries) |boundary| {
        const before = sink.bytes.items.len;
        reader.end_readable = boundary.input_end;
        const data = member < members.len and boundary.input_end == members[member].end;
        if (data) {
            const which = rotation[member];
            const recovery = recoveries[member];
            if (recovery != .none) {
                try recoverSourceDictionary(&decoder, &reader, &sink, members[member], dictionaries, catalogs, which, recovery);
                receipt.dictionary_requests += 1;
            }
        }
        const result = (try decoder.pumpNext(sink.sink())) orelse return error.DictionaryRotationMismatch;
        try std.testing.expectEqual(boundary.input_end, result.input_read);
        try std.testing.expectEqual(boundary.input_end, result.next_input_offset);
        try std.testing.expectEqual(boundary.output_end, result.output_written);
        try std.testing.expectEqual(boundary.output_end, result.next_output_offset);
        try std.testing.expectEqualSlices(u8, plain[before..boundary.output_end], sink.bytes.items[before..]);
        try std.testing.expectEqual(@as(?u32, null), decoder.requiredDictionaryId());
        receipt.binding_boundaries += 1;
        reader.first_readable = boundary.input_end;
        if (data) {
            member += 1;
            if (mode == .replace and member == 1) try decoder.setDictionarySet(catalogs[0]);
        }
        try std.testing.expectEqual(member, result.data_frames);
    }
    try require(member == members.len and (try decoder.pumpNext(sink.sink())) == null);
}

fn recoverSourceDictionary(
    decoder: *SourceDecoder,
    reader: *GuardedSource,
    sink: *vort.BufferByteSink,
    member: Member,
    dictionaries: [2]Dictionary,
    catalogs: [2]Set,
    which: usize,
    recovery: SourceRecovery,
) !void {
    const before = decoder.snapshot();
    try std.testing.expectEqual(member.start, before.next_input_offset);
    const frame_end = reader.end_readable;
    reader.end_readable = member.header_end;
    try std.testing.expectError(error.NeedDictionary, decoder.pumpNext(sink.sink()));
    try std.testing.expectEqual(@as(?u32, dictionaries[which].id), decoder.requiredDictionaryId());
    reader.first_readable = member.header_end;
    const reads = reader.reads;
    try std.testing.expectError(error.NeedDictionary, decoder.pumpNext(sink.sink()));
    switch (recovery) {
        .none => unreachable,
        .replace_catalog => try std.testing.expectError(error.NeedDictionary, decoder.setDictionarySet(catalogs[1 - which])),
        .provide_catalog => try std.testing.expectError(error.NeedDictionary, decoder.provideDictionarySet(catalogs[1 - which])),
        .provide_dictionary => try std.testing.expectError(error.DictionaryMismatch, decoder.provideDictionary(dictionaries[1 - which])),
    }
    try std.testing.expectEqual(before, decoder.snapshot());
    try std.testing.expectEqual(before.output_written, sink.bytes.items.len);
    try std.testing.expectEqual(@as(?u32, dictionaries[which].id), decoder.requiredDictionaryId());
    switch (recovery) {
        .none => unreachable,
        .replace_catalog => try decoder.setDictionarySet(catalogs[which]),
        .provide_catalog => try decoder.provideDictionarySet(catalogs[which]),
        .provide_dictionary => try decoder.provideDictionary(dictionaries[which]),
    }
    try std.testing.expectEqual(reads, reader.reads);
    reader.end_readable = frame_end;
}

fn verifySourceBudget(view: Z.ByteSource, wire: []const u8, plain: []const u8, members: []const Member, workspace: Z.SourceFrameWorkspace, frame_scratch: []u8, options: Z.SourceStreamDecodeOptions, output: []u8) !usize {
    const skip_bytes = markers[0].len + markers[1].len;
    var tight = options;
    tight.max_skippable_bytes = skip_bytes - 1;
    var exact = options;
    exact.max_skippable_bytes = skip_bytes;
    const memory_options: Z.FrameDecodeOptions = .{ .dictionary_set = options.dictionary_set, .max_skippable_bytes = skip_bytes - 1 };
    if (Z.decodedFrameSizeWithOptions(wire, memory_options)) |_| {
        return error.DictionaryRotationMismatch;
    } else |err| if (err != error.OutputLimitExceeded) return err;
    try require(try Z.decodedFrameSizeWithOptions(wire, .{
        .dictionary_set = options.dictionary_set,
        .max_skippable_bytes = skip_bytes,
    }) == plain.len);

    const marker_offset = members[1].start - 8 - markers[1].len;
    const before = members[0].output_end;
    const modes = [_]bool{ false, true };
    for (modes) |verified| {
        @memset(output, canary);
        const refused = if (verified)
            Z.decodeVerifiedSourceStreamIntoWithProgress(view, output, workspace, frame_scratch, tight, null)
        else
            Z.decodeSourceStreamIntoWithProgress(view, output, workspace, tight, null);
        try require(refused == .failed and refused.failed.err == error.OutputLimitExceeded and refused.failed.frame == null);
        const progress = refused.failed.progress;
        try require(progress.checkpoint.compressed_offset == marker_offset and progress.checkpoint.data_frames == 1 and
            progress.checkpoint.skippable_bytes == markers[0].len and progress.complete_output_written == before and
            progress.output_written == before and std.mem.eql(u8, output[0..before], plain[0..before]) and
            std.mem.allEqual(u8, output[before..], canary));
        const resumed = if (verified)
            Z.decodeVerifiedSourceStreamIntoWithProgress(view, output[before..], workspace, frame_scratch, exact, progress.checkpoint)
        else
            Z.decodeSourceStreamIntoWithProgress(view, output[before..], workspace, exact, progress.checkpoint);
        try require(resumed == .complete and resumed.complete.checkpoint.compressed_offset == wire.len and
            resumed.complete.checkpoint.skippable_bytes == skip_bytes and resumed.complete.checkpoint.data_frames == members.len and
            resumed.complete.complete_output_written == plain.len - before and
            std.mem.eql(u8, output[0..plain.len], plain) and output[plain.len] == canary);
    }
    return modes.len;
}
