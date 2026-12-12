const std = @import("std");
const Source = @import("../../io/source.zig").Source;
const Sink = @import("../../io/sink.zig").Sink;
const fixtures = @import("../incremental/tests/dictionary_borrows/fixtures.zig");
const t = std.testing;

const input_base: u64 = (1 << 32) + 137;
const output_base: u64 = (1 << 33) + 891;
const history_len = 32 * 1024;
const sentinel = 0xa5;
const first_plain = "abc";
const first = "\x78\x01" ++ fixtures.stored ++ "\x02\x4d\x01\x27";
const dictionary_frame = fixtures.frame(fixtures.dictionary, &fixtures.tail_match, fixtures.dictionary);
const dictionary_wire = first ++ dictionary_frame.bytes[0..dictionary_frame.len];
const dictionary_plain = first_plain ++ fixtures.dictionary;

const Io = struct {
    input: []const u8,
    output: []u8,
    read_pos: usize = 0,
    write_pos: usize = 0,
    read_stop: ?usize = null,
    write_stop: ?usize = null,
    reads: usize = 0,
    writes: usize = 0,

    fn source(self: *Io, quantum: usize) Source {
        return .{ .context = self, .len = input_base + self.input.len, .read_at = readAt, .max_read_size = quantum };
    }

    fn sink(self: *Io) Sink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen };
    }

    fn readAt(raw: *anyopaque, offset: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.reads += 1;
        const stop = self.read_stop orelse self.input.len;
        if (offset != input_base + self.read_pos or self.read_pos >= stop or
            dest.len == 0 or dest.len > self.input.len - self.read_pos) return error.SourceReadFailed;
        const amount = @min(dest.len, stop - self.read_pos);
        @memcpy(dest[0..amount], self.input[self.read_pos..][0..amount]);
        self.read_pos += amount;
        return amount;
    }

    fn writeAt(raw: *anyopaque, offset: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Io = @ptrCast(@alignCast(raw));
        self.writes += 1;
        const stop = self.write_stop orelse self.output.len;
        if (offset != output_base + self.write_pos or self.write_pos >= stop or
            bytes.len == 0 or bytes.len > self.output.len - self.write_pos) return error.SinkWriteFailed;
        const amount = @min(bytes.len, stop - self.write_pos);
        @memcpy(self.output[self.write_pos..][0..amount], bytes[0..amount]);
        self.write_pos += amount;
        return amount;
    }

    fn setLen(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

pub fn contracts(comptime D: type) !void {
    try rejectIgnoredAdler(D);
    try rejectUnverifiedMember(D);
    try rejectSingleMemberTrailingData(D);
    try growAndRetry(D);
    try supplyDictionaryAndRestore(D);
    try configuredDictionaries(D);
}

fn rejectSingleMemberTrailingData(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    const wire = first ++ "suffix";
    var history: [history_len]u8 = undefined;
    var input_scratch: [wire.len]u8 = undefined;
    var staged: [first_plain.len]u8 = undefined;
    var output: [first_plain.len]u8 = @splat(sentinel);
    var opts = options(D);
    opts.decode.allow_concatenated = false;
    opts.decode.allow_trailing_data = false;

    // Detect the suffix with or without trailing bytes in the footer's batch.
    for ([_]usize{ 1, wire.len }) |chunk| {
        var io = Io{ .input = wire, .output = &output };
        var decoder = try Decoder.init(opts, &history, &input_scratch, &staged);
        try t.expectError(error.TrailingData, decoder.pump(io.source(chunk), io.sink()));
        try t.expectEqual(@as(usize, 0), io.writes);
        try t.expectEqual(@as(u64, 0), decoder.snapshot().complete_output_written);
        try t.expect(decoder.checkpoint() == null);
        try t.expect(std.mem.allEqual(u8, &output, sentinel));
    }
}

fn options(comptime D: type) D.ZlibSourceDecoder.Options {
    return .{ .input_offset = input_base, .output_offset = output_base, .decode = .{ .allow_concatenated = true } };
}

fn firstCheckpoint(comptime D: type) D.ZlibSourceMemberCheckpoint {
    return .{
        .input_read = first.len,
        .output_written = first_plain.len,
        .member_count = 1,
        .member_offset = 0,
        .member_output = first_plain.len,
    };
}

fn rejectIgnoredAdler(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [8]u8 = undefined;
    var staged: [first_plain.len]u8 = undefined;
    var opts = options(D);
    opts.decode.ignore_adler = true;
    try t.expectError(error.InvalidBlockPlan, Decoder.init(opts, &history, &input_scratch, &staged));

    const child = try D.ZlibIncrementalDecoder.init(opts.decode, &history);
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .output_offset = output_base };
    try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, &input_scratch, &staged));
    try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoderAtCheckpoint(range, child, &input_scratch, &staged, firstCheckpoint(D)));
}

fn rejectUnverifiedMember(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    const members = first ++ first;
    var damaged = members.*;
    damaged[damaged.len - 1] ^= 1;
    var history: [history_len]u8 = undefined;
    var input_scratch: [members.len]u8 = undefined;
    var staged: [first_plain.len]u8 = undefined;
    for ([_]struct { input: []const u8, failure: Decoder.Error }{
        .{ .input = &damaged, .failure = error.ChecksumMismatch },
        .{ .input = members[0 .. members.len - 1], .failure = error.TruncatedFrame },
    }) |case| {
        var output: [2 * first_plain.len]u8 = @splat(sentinel);
        var io = Io{ .input = case.input, .output = &output };
        const source = io.source(input_scratch.len);
        const sink = io.sink();
        var decoder = try Decoder.init(options(D), &history, &input_scratch, &staged);
        try t.expectEqual(Decoder.MemberResult{ .member_boundary = firstCheckpoint(D) }, try decoder.pumpToMemberBoundary(source, sink, null));
        const writes = io.writes;
        try t.expectError(case.failure, decoder.pump(source, sink));
        try t.expectEqual(@as(?D.ZlibSourceMemberCheckpoint, firstCheckpoint(D)), decoder.checkpoint());
        const state = decoder.snapshot();
        try t.expectEqual(@as(u64, first_plain.len), state.output_written);
        try t.expectEqual(@as(u64, first_plain.len), state.complete_output_written);
        try t.expectEqual(@as(usize, 0), state.pending_output);
        try t.expectEqual(first_plain.len, io.write_pos);
        try t.expectEqualStrings(first_plain, output[0..first_plain.len]);
        try t.expect(std.mem.allEqual(u8, output[first_plain.len..], sentinel));

        try t.expectEqual(writes, io.writes);
        try t.expectError(case.failure, decoder.pump(source, sink));
        try t.expectEqual(writes, io.writes);
    }
}

fn growAndRetry(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [8]u8 = undefined;
    var small: [2]u8 = undefined;
    var staged: [first_plain.len]u8 = undefined;
    var output: [first_plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = first, .output = &output, .read_stop = first.len - 1, .write_stop = 1 };
    const source = io.source(1);
    const sink = io.sink();
    var decoder = try Decoder.init(options(D), &history, &input_scratch, &small);

    try t.expectError(error.OutputTooSmall, decoder.pump(source, sink));
    try t.expectEqual(@as(?u64, first_plain.len), decoder.snapshot().required_member_scratch_len);
    try t.expectEqualStrings(first_plain[0..small.len], &small);
    try decoder.replaceMemberScratch(&staged);
    @memset(&small, sentinel);
    try t.expectError(error.SourceReadFailed, decoder.pump(source, sink));
    try t.expectEqual(@as(u64, first.len - 1), decoder.snapshot().input_read);
    try t.expectEqualStrings(first_plain, &staged);
    try t.expectEqual(@as(usize, 0), io.writes);
    try t.expect(decoder.checkpoint() == null);

    io.read_stop = null;
    try t.expectError(error.SinkWriteFailed, decoder.pumpToMemberBoundary(source, sink, null));
    const pending = decoder.snapshot();
    try t.expectEqual(@as(u64, first.len), pending.input_read);
    try t.expectEqual(@as(u64, 1), pending.output_written);
    try t.expectEqual(@as(u64, 0), pending.complete_output_written);
    try t.expectEqual(@as(usize, first_plain.len - 1), pending.pending_output);
    try t.expect(decoder.checkpoint() == null);

    const reads = io.reads;
    io.write_stop = null;
    try t.expectEqual(Decoder.MemberResult{ .member_boundary = firstCheckpoint(D) }, try decoder.pumpToMemberBoundary(source, sink, null));
    try t.expectEqual(reads, io.reads);
    try t.expectEqualStrings(first_plain, &output);
    try t.expectEqual(@as(?D.ZlibSourceMemberCheckpoint, firstCheckpoint(D)), decoder.checkpoint());
}

fn supplyDictionaryAndRestore(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [dictionary_wire.len]u8 = undefined;
    var staged: [fixtures.dictionary.len]u8 = undefined;
    var output: [dictionary_plain.len]u8 = @splat(sentinel);
    var io = Io{ .input = dictionary_wire, .output = &output };
    const source = io.source(input_scratch.len);
    const sink = io.sink();
    var opts = options(D);
    opts.decode.expected_output_len = dictionary_plain.len;
    var decoder = try Decoder.init(opts, &history, &input_scratch, &staged);
    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(@as(?u32, 0x0ea6_02b8), decoder.requiredDictionaryId());
    const paused = decoder.snapshot();
    try t.expectEqual(@as(u64, first.len + 6), paused.input_read);
    try t.expectEqual(@as(u64, first_plain.len), paused.output_written);
    try t.expectEqual(@as(usize, 0), paused.staged_output);
    const saved = decoder.checkpoint() orelse return error.MissingCheckpoint;
    try t.expectEqual(firstCheckpoint(D), saved);
    try t.expectEqualStrings(first_plain, output[0..first_plain.len]);
    try t.expect(std.mem.allEqual(u8, output[first_plain.len..], sentinel));

    const reads = io.reads;
    const writes = io.writes;
    try t.expectError(error.DictionaryMismatch, decoder.provideDictionary("wrong"));
    try t.expectError(error.NeedDictionary, decoder.pump(source, sink));
    try t.expectEqual(paused, decoder.snapshot());
    try t.expectEqual(reads, io.reads);
    try t.expectEqual(writes, io.writes);

    var dictionary = fixtures.dictionary[0..fixtures.dictionary.len].*;
    try decoder.provideDictionary(&dictionary);
    @memset(&dictionary, sentinel);
    try t.expect(decoder.requiredDictionaryId() == null);
    const done = try decoder.pump(source, sink);
    try t.expectEqual(Decoder.Result{
        .input_read = dictionary_wire.len,
        .output_written = dictionary_plain.len,
        .next_input_offset = input_base + dictionary_wire.len,
        .next_output_offset = output_base + dictionary_plain.len,
    }, done);
    try t.expectEqual(reads, io.reads);
    try t.expectEqualStrings(dictionary_plain, &output);

    const finished_checkpoint: D.ZlibSourceMemberCheckpoint = .{
        .input_read = dictionary_wire.len,
        .output_written = dictionary_plain.len,
        .member_count = 2,
        .member_offset = first.len,
        .member_output = fixtures.dictionary.len,
    };
    try t.expectEqual(@as(?D.ZlibSourceMemberCheckpoint, finished_checkpoint), decoder.checkpoint());
    var entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.entry(fixtures.dictionary)};
    const child = try D.ZlibIncrementalDecoder.initWithDictionarySet(opts.decode, &history, D.ZlibDictionarySet.fromEntries(&entries));
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .input_len = dictionary_wire.len, .output_offset = output_base };
    try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoderAtCheckpoint(range, child, &input_scratch, std.mem.asBytes(&entries), saved));
    var restored = try Decoder.initFromDecoderAtCheckpoint(range, child, &input_scratch, &staged, saved);
    try t.expectEqual(@as(?D.ZlibSourceMemberCheckpoint, saved), restored.checkpoint());
    try t.expectEqual(saved.output_written, restored.snapshot().complete_output_written);
    io.read_pos = first.len;
    io.write_pos = first_plain.len;
    @memset(output[first_plain.len..], sentinel);
    try t.expectEqual(done, try restored.pump(io.source(1), sink));
    try t.expectEqual(@as(?D.ZlibSourceMemberCheckpoint, finished_checkpoint), restored.checkpoint());
    try t.expectEqualStrings(dictionary_plain, &output);
}

fn configuredDictionaries(comptime D: type) !void {
    const Decoder = D.ZlibVerifiedSourceDecoder;
    const Child = D.ZlibIncrementalDecoder;
    var history: [history_len]u8 = undefined;
    var input_scratch: [8]u8 = undefined;
    var staged: [fixtures.dictionary.len]u8 = undefined;
    var dictionary = fixtures.dictionary[0..fixtures.dictionary.len].*;
    var entries = [_]D.ZlibDictionaryEntry{D.ZlibDictionarySet.entry(&dictionary)};
    const prepared = D.ZlibPreparedDictionary.init(&dictionary);
    const range: D.SourceRangeOptions = .{ .input_offset = input_base, .output_offset = output_base };
    const opts: Child.Options = .{ .expected_output_len = fixtures.dictionary.len };
    for ([_]enum { bytes, prepared, set }{ .bytes, .prepared, .set }) |mode| {
        const child = switch (mode) {
            .bytes => try Child.initWithDictionary(opts, &history, &dictionary),
            .prepared => try Child.initWithPreparedDictionary(opts, &history, prepared),
            .set => try Child.initWithDictionarySet(opts, &history, D.ZlibDictionarySet.fromEntries(&entries)),
        };
        try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, &input_scratch, &dictionary));
        var decoder = try Decoder.initFromDecoder(range, child, &input_scratch, &staged);
        try t.expectError(error.InvalidBlockPlan, decoder.replaceMemberScratch(&dictionary));
        if (mode == .set) {
            const entry_storage = std.mem.asBytes(&entries);
            try t.expectError(error.InvalidBlockPlan, Decoder.initFromDecoder(range, child, &input_scratch, entry_storage));
            try t.expectError(error.InvalidBlockPlan, decoder.replaceMemberScratch(entry_storage));
        }

        var output: [fixtures.dictionary.len]u8 = @splat(sentinel);
        var io = Io{ .input = dictionary_frame.slice(), .output = &output };
        const result = try decoder.pump(io.source(input_scratch.len), io.sink());
        try t.expectEqual(@as(u64, dictionary_frame.len), result.input_read);
        try t.expectEqual(@as(u64, fixtures.dictionary.len), result.output_written);
        try t.expect(decoder.requiredDictionaryId() == null);
        try t.expectEqualStrings(fixtures.dictionary, &output);
    }
}
