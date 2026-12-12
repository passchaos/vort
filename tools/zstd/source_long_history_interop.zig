//! Opt-in Source audit of checksummed libzstd 1.6.0 frames with a 128 MiB window.
const std = @import("std");
const vort = @import("vort");
const Runtime = @import("libzstd_runtime.zig").Runtime;
const ReferenceStream = @import("source_sink_stream_reference.zig").Stream;
const Sha256 = std.crypto.hash.sha2.Sha256;

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const Decoder = vort.ZstdSourceSinkDecoder;
const zstd = vort.zstd;
const input_base: u64 = 0x1_0000_0042;
const output_base: u64 = 0x2_0000_0031;
const window = 128 * 1024 * 1024;
const distance = 64 * 1024 * 1024 + 8;
const match_len = 128;
const plain_len = distance + match_len;
const read_sizes = [_]usize{ 1, 3, 7 };
const write_size = 8179;
const dictionary_sha256 = "aa56fb284569ef60abab30c3bd943d01d662f2344791d45d23d13533a64045e9";

const Fixture = struct {
    file: []const u8,
    wire_len: usize,
    header_len: usize,
    first_block_end: usize,
    dictionary_id: ?u32 = null,
    wire_sha256: []const u8,

    // The exact hashes pin the independent large_history_wire.py inspection:
    // 514 blocks each, with a final singleton matching 128 bytes at distance
    // 67,108,872. The catalog frame also starts with a 128-byte dictionary
    // match, before any frame output is available.
    const all = [_]Fixture{
        .{
            .file = "far.zst",
            .wire_len = 4250,
            .header_len = 6,
            .first_block_end = 137,
            .wire_sha256 = "e6b5aa3f98e473cc88302190261f5ef616345ed673341f72fb475606b24472d8",
        },
        .{
            .file = "catalog.zst",
            .wire_len = 4133,
            .header_len = 10,
            .first_block_end = 20,
            .dictionary_id = 2080808269,
            .wire_sha256 = "a2ccc4359b502a87e317ce9269782881b96f565e1eb254015992fa7b1a6aaa46",
        },
    };

    fn cuts(self: Fixture) [14]Cut {
        const last_block = self.wire_len - 17;
        const footer = self.wire_len - 4;
        return .{
            .{ .wire_len = 1, .output_written = 0 },
            .{ .wire_len = self.header_len - 1, .output_written = 0 },
            .{ .wire_len = self.header_len, .output_written = 0 },
            .{ .wire_len = self.first_block_end - 1, .output_written = 0 },
            .{ .wire_len = self.first_block_end, .output_written = match_len },
            .{ .wire_len = last_block, .output_written = distance },
            .{ .wire_len = last_block + 1, .output_written = distance },
            .{ .wire_len = last_block + 2, .output_written = distance },
            .{ .wire_len = last_block + 3, .output_written = distance },
            .{ .wire_len = footer - 1, .output_written = distance },
            .{ .wire_len = footer, .output_written = plain_len },
            .{ .wire_len = footer + 1, .output_written = plain_len },
            .{ .wire_len = footer + 2, .output_written = plain_len },
            .{ .wire_len = footer + 3, .output_written = plain_len },
        };
    }
};

const Cut = struct { wire_len: usize, output_written: usize };

const Source = struct {
    wire: []const u8,
    declared_len: usize,
    read_size: usize,
    minimum_offset: usize = 0,
    furthest_offset: usize = 0,
    short_reads: usize = 0,
    eof_reads: usize = 0,

    fn view(self: *Source) vort.ByteSource {
        return .{
            .context = self,
            .len = input_base + self.declared_len + 32,
            .read_at = readAt,
            .max_read_size = 23,
        };
    }

    fn readAt(raw: *anyopaque, absolute: u64, dest: []u8) error{SourceReadFailed}!usize {
        const self: *Source = @ptrCast(@alignCast(raw));
        if (absolute < input_base or absolute - input_base >= self.declared_len)
            return error.SourceReadFailed;
        const offset: usize = @intCast(absolute - input_base);
        if (offset < self.minimum_offset or dest.len > 23 or dest.len > self.declared_len - offset)
            return error.SourceReadFailed;
        if (offset >= self.wire.len) {
            self.eof_reads += 1;
            return 0;
        }
        const amount = @min(dest.len, self.read_size, self.wire.len - offset);
        @memcpy(dest[0..amount], self.wire[offset..][0..amount]);
        self.short_reads += @intFromBool(amount < dest.len);
        self.furthest_offset = @max(self.furthest_offset, offset + amount);
        return amount;
    }
};

const Sink = struct {
    source: *const Source,
    plain: []const u8,
    written: usize = 0,
    attempts: usize = 0,
    short_writes: usize = 0,
    input_at_first_write: ?usize = null,

    fn view(self: *Sink) vort.ByteSink {
        return .{ .context = self, .write_at = writeAt, .set_len = setLen, .max_write_size = 8191 };
    }

    fn writeAt(raw: *anyopaque, absolute: u64, bytes: []const u8) error{SinkWriteFailed}!usize {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        const amount = @min(write_size, bytes.len);
        if (absolute != output_base + self.written or amount == 0 or bytes.len > 8191 or
            amount > self.plain.len - self.written) return error.SinkWriteFailed;
        if (!std.mem.eql(u8, self.plain[self.written..][0..amount], bytes[0..amount])) {
            std.debug.print("Mismatched plaintext in sink write at {d}\n", .{self.written});
            return error.SinkWriteFailed;
        }
        if (self.input_at_first_write == null) self.input_at_first_write = self.source.furthest_offset;
        self.written += amount;
        self.short_writes += @intFromBool(amount < bytes.len);
        return amount;
    }

    fn setLen(raw: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        const self: *Sink = @ptrCast(@alignCast(raw));
        self.attempts += 1;
        return error.SinkWriteFailed;
    }
};

const Expected = union(enum) {
    complete,
    catalog_recovery,
    truncated: usize,
    checksum,
    window_limit,
};

const Audit = struct {
    workspace: zstd.SourceFrameWorkspace,
    scratch: []u8,
    plain: []const u8,
    fixture: Fixture,
    dictionary: ?zstd.NativeDictionary,

    fn run(self: Audit, wire: []const u8, declared_len: usize, read_size: usize, verified: bool, expected: Expected) !void {
        errdefer std.debug.print("Source long history failed: fixture={s} wire={d}/{d} read={d} verified={} case={s}\n", .{
            self.fixture.file, wire.len, declared_len, read_size, verified, @tagName(expected),
        });
        var source: Source = .{ .wire = wire, .declared_len = declared_len, .read_size = read_size };
        var sink: Sink = .{ .source = &source, .plain = self.plain };
        var decoder: Decoder = undefined;
        const recover_catalog = expected == .catalog_recovery;
        var dict_entries: [1]zstd.NativeDictionary = undefined;
        const catalog = if (self.dictionary) |dictionary| catalog: {
            dict_entries[0] = dictionary;
            break :catalog zstd.NativeDictionarySet.init(&dict_entries);
        } else null;
        var full_workspace = self.workspace;
        const history_len = window + if (self.dictionary) |dict| dict.content.len else @as(usize, 0);
        full_workspace.history = self.workspace.history[0..history_len];
        var initial_workspace = full_workspace;
        if (recover_catalog) initial_workspace.history = full_workspace.history[0 .. history_len - 1];
        const options: Decoder.Options = .{
            .input_offset = input_base,
            .input_len = declared_len,
            .output_offset = output_base,
            .retry_frame_admission_limits = recover_catalog,
            .decode = .{
                .max_window_size = if (expected == .window_limit) window - 1 else window,
                .frame_decoded_max = plain_len,
                .total_decoded_max = plain_len,
                .dictionary_set = if (recover_catalog) null else catalog,
            },
        };
        if (verified) {
            try decoder.initVerified(source.view(), initial_workspace, self.scratch, options);
        } else {
            try decoder.init(source.view(), initial_workspace, options);
        }
        if (recover_catalog) try self.recoverCatalog(&decoder, &source, &sink, catalog.?, full_workspace);

        const result = decoder.pump(sink.view());
        const progress = decoder.snapshot();
        try expectEqual(sink.written, progress.output_written);
        try expectEqual(output_base + sink.written, progress.next_output_offset);
        if (expected == .complete or recover_catalog) {
            const done = try result;
            try expectEqual(wire.len, done.input_read);
            try expectEqual(input_base + wire.len, done.next_input_offset);
            try expectEqual(plain_len, done.output_written);
            try expectEqual(plain_len, progress.complete_output_written);
            try expectEqual(1, done.data_frames);
            try expectEqual(0, done.skippable_frames);
            try expect(progress.done);
            try expect(sink.short_writes != 0);
            try expectEqual(@as(?usize, if (verified) wire.len else self.fixture.first_block_end), sink.input_at_first_write);
        } else {
            const failure: Decoder.Error = switch (expected) {
                .complete, .catalog_recovery => unreachable,
                .truncated => error.TruncatedFrame,
                .checksum => error.ChecksumMismatch,
                .window_limit => error.OutputLimitExceeded,
            };
            try expectError(failure, result);
            const published = if (verified) 0 else switch (expected) {
                .complete, .catalog_recovery => unreachable,
                .truncated => |written| written,
                .checksum => plain_len,
                .window_limit => 0,
            };
            try expectEqual(published, sink.written);
            try expectEqual(input_base, progress.next_input_offset);
            try expectEqual(0, progress.complete_output_written);
            try expectEqual(0, progress.pending_output);
            try expectEqual(0, progress.data_frames);
            try expect(!progress.done);
            if (verified or expected == .window_limit) try expectEqual(0, sink.attempts);
            if (declared_len > wire.len) try expect(source.eof_reads != 0);
        }
        if (expected != .window_limit and wire.len > self.fixture.header_len and read_size == 1)
            try expect(source.short_reads != 0);
    }

    fn recoverCatalog(
        self: Audit,
        decoder: *Decoder,
        source: *Source,
        sink: *Sink,
        catalog: zstd.NativeDictionarySet,
        workspace: zstd.SourceFrameWorkspace,
    ) !void {
        try expectError(error.NeedDictionary, decoder.pump(sink.view()));
        try expectEqual(self.fixture.dictionary_id, decoder.requiredDictionaryId());
        try expectEqual(self.fixture.header_len, source.furthest_offset);
        try expectEqual(0, sink.attempts);
        try decoder.setDictionarySet(catalog);
        source.minimum_offset = self.fixture.header_len;
        try expectError(error.OutputTooSmall, decoder.pump(sink.view()));
        const refused = decoder.frameAdmissionFailure() orelse return error.MissingAdmissionFailure;
        try expectEqual(error.OutputTooSmall, refused.reason);
        try expectEqual(self.fixture.dictionary_id.?, refused.dictionary_id);
        try expectEqual(@as(?u64, window), refused.window_size);
        try expectEqual(self.fixture.header_len, source.furthest_offset);
        try expectEqual(0, sink.attempts);
        try decoder.retryFrameAdmissionWithWorkspace(.{}, workspace);
    }
};

const SetParameter = *const fn (*anyopaque, c_int, c_int) callconv(.c) usize;
const LoadDictionary = *const fn (*anyopaque, [*]const u8, usize) callconv(.c) usize;
const ReferenceResult = struct {
    status: enum { complete, truncated, checksum },
    read: usize,
    written: usize,
};

const Reference = struct {
    runtime: *Runtime,
    set_parameter: SetParameter,
    load_dictionary: LoadDictionary,
    output: []u8,

    fn init(runtime: *Runtime, output: []u8) !Reference {
        return .{
            .runtime = runtime,
            .set_parameter = runtime.library.lookup(SetParameter, "ZSTD_DCtx_setParameter") orelse return error.ReferenceUnavailable,
            .load_dictionary = runtime.library.lookup(LoadDictionary, "ZSTD_DCtx_loadDictionary") orelse return error.ReferenceUnavailable,
            .output = output,
        };
    }

    fn decode(self: Reference, wire: []const u8, dictionary: []const u8, plain: []const u8, read_size: usize) !ReferenceResult {
        var stream = try ReferenceStream.init(self.runtime, wire);
        defer stream.deinit();
        // ZSTD_d_windowLogMax = 100 in zstd.h.
        if (self.runtime.is_error(self.set_parameter(stream.context, 100, 27)) != 0)
            return error.ReferenceDecodeFailed;
        if (dictionary.len != 0 and self.runtime.is_error(self.load_dictionary(stream.context, dictionary.ptr, dictionary.len)) != 0)
            return error.ReferenceDecodeFailed;
        stream.input.size = @min(wire.len, read_size);
        const status: @FieldType(ReferenceResult, "status") = while (true) {
            const hint = stream.step(self.output, write_size) catch |err| switch (err) {
                error.ChecksumMismatch => break .checksum,
                error.ReferenceDecodeStalled => {
                    try expectEqual(wire.len, stream.input.pos);
                    break .truncated;
                },
                else => return err,
            };
            if (hint == 0) break .complete;
            if (stream.input.pos == stream.input.size)
                stream.input.size += @min(wire.len - stream.input.size, read_size);
        };
        try expect(stream.written <= plain.len);
        try expect(std.mem.eql(u8, plain[0..stream.written], self.output[0..stream.written]));
        return .{ .status = status, .read = stream.input.pos, .written = stream.written };
    }
};

pub fn verify(io: std.Io, allocator: std.mem.Allocator, out: *std.Io.Writer, runtime: *Runtime, path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const storage = arena.allocator();
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});
    defer directory.close(io);
    const dictionary_bytes = try directory.readFileAlloc(io, "catalog.dict", storage, .limited(257));
    try expectEqual(256, dictionary_bytes.len);
    try expectDigest(dictionary_bytes, dictionary_sha256);
    const dictionary = (try zstd.NativeDictionary.initFromStandardDictionary(dictionary_bytes)).dictionary;
    try expectEqual(142, dictionary.content.len);

    var literals: [17]u8 = undefined;
    var sequences: [31]u8 = undefined;
    const workspace: zstd.SourceFrameWorkspace = .{
        .history = try storage.alloc(u8, window + dictionary.content.len),
        .staging = try storage.alloc(u8, 128 * 1024),
        .literal_page = &literals,
        .sequence_page = &sequences,
    };
    const scratch = try storage.alloc(u8, plain_len);
    const plain = try storage.alloc(u8, plain_len);
    @memset(plain, 0);
    const reference = try Reference.init(runtime, try storage.alloc(u8, plain_len + 1));

    for (Fixture.all) |fixture| {
        const wire = try directory.readFileAlloc(io, fixture.file, storage, .limited(fixture.wire_len + 1));
        try expectEqual(fixture.wire_len, wire.len);
        try expectDigest(wire, fixture.wire_sha256);
        const catalog = fixture.dictionary_id != null;
        if (catalog) {
            try expectEqual(fixture.dictionary_id.?, dictionary.id);
            @memcpy(plain[0..match_len], dictionary_bytes[dictionary_bytes.len - match_len ..]);
        } else {
            for (plain[0..match_len], 0..) |*byte, i| byte.* = @truncate(i * 23 + 137);
        }
        @memcpy(plain[distance..], plain[0..match_len]);
        const audit: Audit = .{
            .workspace = workspace,
            .scratch = scratch,
            .plain = plain,
            .fixture = fixture,
            .dictionary = if (catalog) dictionary else null,
        };
        try verifyFixture(out, reference, wire, if (catalog) dictionary_bytes else &.{}, audit);
    }
}

fn expectDigest(bytes: []const u8, expected: []const u8) !void {
    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &hash, .{});
    try std.testing.expectEqualStrings(expected, &std.fmt.bytesToHex(hash, .lower));
}

fn verifyFixture(out: *std.Io.Writer, reference: Reference, wire: []u8, dictionary: []const u8, audit: Audit) !void {
    const fixture = audit.fixture;
    errdefer std.debug.print("Source long history fixture {s}\n", .{fixture.file});
    const cuts = fixture.cuts();
    for (read_sizes) |size| {
        try expectEqual(ReferenceResult{ .status = .complete, .read = wire.len, .written = plain_len }, try reference.decode(wire, dictionary, audit.plain, size));
    }
    for (cuts) |cut| {
        // libzstd streams an incomplete raw block, while Vort delivers full
        // blocks. The difference only applies to the uncompressed first block.
        const partial_raw = fixture.dictionary_id == null and cut.wire_len == fixture.first_block_end - 1;
        const reference_written = if (partial_raw) match_len - 1 else cut.output_written;
        try expectEqual(ReferenceResult{ .status = .truncated, .read = cut.wire_len, .written = reference_written }, try reference.decode(wire[0..cut.wire_len], dictionary, audit.plain, 7));
    }
    for ([_]bool{ false, true }) |verified| {
        for (read_sizes) |size| try audit.run(wire, wire.len, size, verified, .complete);
        if (audit.dictionary != null) try audit.run(wire, wire.len, 1, verified, .catalog_recovery);
        for (cuts) |cut| try audit.run(wire[0..cut.wire_len], cut.wire_len, 1, verified, .{ .truncated = cut.output_written });
        try audit.run(wire[0 .. wire.len - 1], wire.len, 1, verified, .{ .truncated = plain_len });
        try audit.run(wire, wire.len, 1, verified, .window_limit);
    }
    wire[wire.len - 1] ^= 0x80;
    defer wire[wire.len - 1] ^= 0x80;
    const bad_checksum = try reference.decode(wire, dictionary, audit.plain, 1);
    try expectEqual(.checksum, bad_checksum.status);
    try expectEqual(plain_len, bad_checksum.written);
    for ([_]bool{ false, true }) |verified| try audit.run(wire, wire.len, 1, verified, .checksum);
    try out.print(
        "fixture={s} compressed={d} decoded={d} window={d} blocks=514 far_distance={d} dictionary_id={?d} sha256={s} reference_short_read_runs={d} reference_cuts={d} source_complete_runs={d} source_truncation_runs={d} source_checksum_rejections=2 source_window_rejections=2 catalog_recoveries={d} status=ok\n",
        .{
            fixture.file,   wire.len, plain_len,                                                               window,             distance,                                           fixture.dictionary_id, fixture.wire_sha256,
            read_sizes.len, cuts.len, 2 * read_sizes.len + @as(usize, if (audit.dictionary != null) 2 else 0), 2 * (cuts.len + 1), @as(usize, if (audit.dictionary != null) 2 else 0),
        },
    );
    try out.flush();
}
