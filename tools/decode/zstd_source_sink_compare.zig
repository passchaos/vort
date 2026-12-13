//! Paired wall-time comparison of retained Zstd source-to-sink workspaces.
const std = @import("std");
const vort = @import("vort");
const provenance = @import("benchmark_provenance");
const Runtime = @import("libzstd_runtime").Runtime;
const Reference = @import("zstd_source_sink_reference.zig").Reference;
const sampling = @import("sampling.zig");

const file_limit = 256 * 1024 * 1024;
const entropy_page_len = 64 * 1024;

const Options = struct {
    input_path: ?[]const u8 = null,
    encoded_path: ?[]const u8 = null,
    reference_path: ?[]const u8 = null,
    read_size: usize = 64 * 1024,
    write_size: usize = 64 * 1024,
    iterations: usize = 1,
    rounds: usize = 6,
    warmup: usize = 2,
    resident_input: bool = false,
    block_input: bool = false,
    reference_resident: bool = false,
    history_as_output: bool = false,
    history_extra_blocks: usize = 0,

    fn parse(args: *std.process.Args.Iterator) !Options {
        const Key = enum {
            @"--input",
            @"--encoded-input",
            @"--libzstd",
            @"--read-size",
            @"--write-size",
            @"--iterations",
            @"--rounds",
            @"--warmup",
            @"--resident-input",
            @"--block-input",
            @"--reference-resident",
            @"--history-as-output",
            @"--history-extra-blocks",
        };
        var options: Options = .{};
        while (args.next()) |arg| {
            const key = std.meta.stringToEnum(Key, arg) orelse return error.UnknownArgument;
            const value = args.next() orelse return error.MissingArgument;
            switch (key) {
                .@"--input" => options.input_path = value,
                .@"--encoded-input" => options.encoded_path = value,
                .@"--libzstd" => options.reference_path = value,
                .@"--read-size" => options.read_size = try std.fmt.parseInt(usize, value, 10),
                .@"--write-size" => options.write_size = try std.fmt.parseInt(usize, value, 10),
                .@"--iterations" => options.iterations = try std.fmt.parseInt(usize, value, 10),
                .@"--rounds" => options.rounds = try std.fmt.parseInt(usize, value, 10),
                .@"--warmup" => options.warmup = try std.fmt.parseInt(usize, value, 10),
                .@"--reference-resident" => options.reference_resident = try std.fmt.parseInt(u1, value, 10) != 0,
                .@"--resident-input" => options.resident_input = try std.fmt.parseInt(u1, value, 10) != 0,
                .@"--block-input" => options.block_input = try std.fmt.parseInt(u1, value, 10) != 0,
                .@"--history-as-output" => options.history_as_output = try std.fmt.parseInt(u1, value, 10) != 0,
                .@"--history-extra-blocks" => options.history_extra_blocks = try std.fmt.parseInt(usize, value, 10),
            }
        }
        if (options.input_path == null or options.encoded_path == null or options.reference_path == null)
            return error.MissingArgument;
        if (options.block_input and options.resident_input) return error.InvalidSamplingOptions;
        if (!std.fs.path.isAbsolute(options.reference_path.?)) return error.ReferencePathMustBeAbsolute;
        if (options.read_size == 0 or options.read_size > file_limit or options.write_size == 0 or
            options.iterations == 0 or options.rounds < 2 or options.rounds % 2 != 0 or options.warmup % 2 != 0 or
            options.rounds > 4096 or options.warmup > 4096) return error.InvalidSamplingOptions;
        return options;
    }
};

const Counts = struct {
    read_calls: u64 = 0,
    read_bytes: u64 = 0,
    write_calls: u64 = 0,
    write_bytes: u64 = 0,
};

const Transfer = struct {
    input: []const u8,
    output: []u8,
    read_limit: usize,
    write_limit: usize,
    written: usize = 0,
    counts: Counts = .{},

    fn source(self: *Transfer, comptime inspect: bool) vort.ByteSource {
        return .{
            .context = self,
            .len = self.input.len,
            .max_read_size = self.read_limit,
            .read_at = if (inspect) readCounted else read,
        };
    }

    fn sink(self: *Transfer, comptime inspect: bool) vort.ByteSink {
        return .{
            .context = self,
            .max_write_size = self.write_limit,
            .write_at = if (inspect) writeCounted else write,
            .set_len = unexpectedFinish,
        };
    }

    fn read(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Transfer = @ptrCast(@alignCast(raw));
        const start = std.math.cast(usize, offset) orelse return error.SourceReadFailed;
        if (start > self.input.len or output.len == 0 or output.len > self.input.len - start)
            return error.SourceReadFailed;
        @memcpy(output, self.input[start..][0..output.len]);
        return output.len;
    }

    fn readCounted(raw: *anyopaque, offset: u64, output: []u8) error{SourceReadFailed}!usize {
        const self: *Transfer = @ptrCast(@alignCast(raw));
        if (output.len > self.read_limit) return error.SourceReadFailed;
        const size = try read(raw, offset, output);
        self.counts.read_calls += 1;
        self.counts.read_bytes += size;
        return size;
    }

    fn write(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Transfer = @ptrCast(@alignCast(raw));
        if (offset != self.written or input.len == 0 or input.len > self.output.len - self.written)
            return error.SinkWriteFailed;
        @memcpy(self.output[self.written..][0..input.len], input);
        self.written += input.len;
        return input.len;
    }

    fn writeCounted(raw: *anyopaque, offset: u64, input: []const u8) error{SinkWriteFailed}!usize {
        const self: *Transfer = @ptrCast(@alignCast(raw));
        if (input.len > self.write_limit) return error.SinkWriteFailed;
        const size = try write(raw, offset, input);
        self.counts.write_calls += 1;
        self.counts.write_bytes += size;
        return size;
    }

    fn unexpectedFinish(_: *anyopaque, _: u64) error{SinkWriteFailed}!void {
        return error.SinkWriteFailed;
    }
};

fn workspaceSizes(bytes: []const u8) !struct { history: usize, staging: usize } {
    var source: vort.SliceByteSource = .{ .bytes = bytes };
    var cursor = try vort.ZstdSourceStreamCursor.init(source.source(), .standard);
    var history: usize = 0;
    var staging: usize = 0;
    while (try cursor.next()) |element| switch (element) {
        .skippable => {},
        .legacy => return error.UnsupportedBenchmarkInput,
        .data => |frame| {
            if (frame.dictionary_id != 0) return error.UnsupportedBenchmarkInput;
            history = @max(history, std.math.cast(usize, frame.window_size) orelse return error.UnsupportedBenchmarkInput);
            staging = @max(staging, frame.block_size_max);
            _ = try cursor.skipData(.{});
        },
    };
    if (history > file_limit) return error.UnsupportedBenchmarkInput;
    return .{ .history = history, .staging = staging };
}

const State = struct {
    io: std.Io,
    options: Options,
    wire: sampling.GuardedBuffer,
    original_wire: []const u8,
    plaintext: []const u8,
    vort_decoder: *vort.ZstdSourceSinkDecoder,
    workspace: vort.ZstdSourceFrameWorkspace,
    reference: *Reference,
    reference_input: []u8,
    reference_output: []u8,

    fn decode(self: *State, comptime side: sampling.Implementation, output: []u8, comptime inspect: bool) !Counts {
        var transfer: Transfer = .{
            .input = self.wire.data,
            .output = output,
            .read_limit = self.options.read_size,
            .write_limit = self.options.write_size,
        };
        const source = transfer.source(inspect);
        const sink = transfer.sink(inspect);
        const result = if (side == .vort) blk: {
            var resident: vort.ResidentByteSource = .{ .input = source, .bytes = self.wire.data };
            var buffered: vort.BlockReadByteSource = .{ .input = source };
            const input = if (self.options.resident_input)
                resident.source()
            else if (self.options.block_input)
                buffered.source()
            else
                source;
            try self.vort_decoder.init(input, self.workspace, .{
                .decode = .{ .total_decoded_max = self.plaintext.len },
                .history_as_output = self.options.history_as_output,
            });
            break :blk try self.vort_decoder.pump(sink);
        } else reference: {
            var resident: vort.ResidentByteSource = .{ .input = source, .bytes = self.wire.data };
            const input = if (self.options.reference_resident) resident.source() else source;
            break :reference try self.reference.decode(input, sink, self.reference_input, self.reference_output);
        };
        if (result.input_read != self.wire.data.len or result.output_written != self.plaintext.len or
            transfer.written != self.plaintext.len) return error.DecodeProgressMismatch;
        return transfer.counts;
    }

    fn verify(self: *const State, output: sampling.GuardedBuffer) !void {
        try self.wire.validate();
        try output.validate();
        if (!std.mem.eql(u8, self.wire.data, self.original_wire)) return error.InputChanged;
        if (!std.mem.eql(u8, output.data, self.plaintext)) return error.OutputMismatch;
    }

    fn measure(self: *State, comptime side: sampling.Implementation, output: sampling.GuardedBuffer) !sampling.Sample {
        @memset(output.data, if (side == .vort) 0xa5 else 0x5a);
        var mix: u64 = 0;
        const start = std.Io.Clock.awake.now(self.io);
        for (0..self.options.iterations) |_| {
            _ = try self.decode(side, output.data, false);
            mix +%= self.plaintext.len;
            if (output.data.len != 0) mix +%= output.data[0];
        }
        const elapsed = start.durationTo(std.Io.Clock.awake.now(self.io)).nanoseconds;
        if (elapsed <= 0) return error.InvalidTimerDuration;
        try self.verify(output);
        return .{ .ns = @intCast(elapsed), .mix = mix };
    }
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const options = try Options.parse(&args);
    const plain = try std.Io.Dir.cwd().readFileAlloc(init.io, options.input_path.?, allocator, .limited(file_limit));
    defer allocator.free(plain);
    const encoded = try std.Io.Dir.cwd().readFileAlloc(init.io, options.encoded_path.?, allocator, .limited(file_limit));
    defer allocator.free(encoded);
    const wire = try sampling.GuardedBuffer.init(allocator, encoded.len);
    defer wire.deinit(allocator);
    @memcpy(wire.data, encoded);
    const vort_output = try sampling.GuardedBuffer.init(allocator, plain.len);
    defer vort_output.deinit(allocator);
    const reference_output = try sampling.GuardedBuffer.init(allocator, plain.len);
    defer reference_output.deinit(allocator);

    var runtime = try Runtime.openPath(options.reference_path.?);
    defer runtime.deinit();
    var reference = try Reference.init(&runtime);
    defer reference.deinit();
    const decoder = try allocator.create(vort.ZstdSourceSinkDecoder);
    defer allocator.destroy(decoder);
    const sizes = try workspaceSizes(wire.data);
    const extra_history = try std.math.mul(usize, options.history_extra_blocks, sizes.staging);
    const history_len = try std.math.add(usize, sizes.history, extra_history);
    const block_end = try std.math.add(usize, history_len, sizes.staging);
    const work_len = try std.math.add(usize, block_end, 2 * entropy_page_len);
    const work = try allocator.alloc(u8, work_len);
    defer allocator.free(work);
    const input_page = try allocator.alloc(u8, options.read_size);
    defer allocator.free(input_page);
    const output_page = try allocator.alloc(u8, reference.outCapacity());
    defer allocator.free(output_page);

    var state: State = .{
        .io = init.io,
        .options = options,
        .wire = wire,
        .original_wire = encoded,
        .plaintext = plain,
        .vort_decoder = decoder,
        .workspace = .{
            .history = work[0..history_len],
            .staging = work[history_len..block_end],
            .literal_page = work[block_end..][0..entropy_page_len],
            .sequence_page = work[block_end + entropy_page_len ..],
        },
        .reference = &reference,
        .reference_input = input_page,
        .reference_output = output_page,
    };
    const vort_callbacks = try state.decode(.vort, vort_output.data, true);
    try state.verify(vort_output);
    const reference_callbacks = try state.decode(.reference, reference_output.data, true);
    try state.verify(reference_output);
    const context_bytes = reference.contextBytes();

    const pairs = try allocator.alloc(sampling.Pair, options.warmup + options.rounds);
    defer allocator.free(pairs);
    for (pairs, 0..) |*pair, pair_id| {
        if (sampling.firstForPair(pair_id) == .vort) {
            const first = try state.measure(.vort, vort_output);
            const second = try state.measure(.reference, reference_output);
            pair.* = sampling.makePair(pair_id, first, second);
        } else {
            const first = try state.measure(.reference, reference_output);
            const second = try state.measure(.vort, vort_output);
            pair.* = sampling.makePair(pair_id, second, first);
        }
    }
    if (context_bytes != reference.contextBytes()) return error.ReferenceWorkspaceChanged;

    const origin = try provenance.capture(init.io, allocator, init.minimal.args, "single");
    defer origin.deinit(allocator);
    const maps_file = try std.Io.Dir.openFileAbsolute(init.io, "/proc/self/maps", .{});
    defer maps_file.close(init.io);
    var maps_buffer: [4096]u8 = undefined;
    var maps_reader = maps_file.readerStreaming(init.io, &maps_buffer);
    const maps = try maps_reader.interface.allocRemaining(allocator, .limited(16 * 1024 * 1024));
    defer allocator.free(maps);
    const libraries = try sampling.mappedLibrariesAlloc(allocator, maps);
    defer {
        for (libraries) |path| allocator.free(path);
        allocator.free(libraries);
    }
    const plain_sha = provenance.sha256Hex(plain);
    const wire_sha = provenance.sha256Hex(encoded);
    const report = .{
        .schema = "vort.zstd.source-sink-compare.v1",
        .lifecycle = "retained-workspaces",
        .resident_input = options.resident_input,
        .block_input = options.block_input,
        .reference_resident = options.reference_resident,
        .history_as_output = options.history_as_output,
        .history_extra_blocks = options.history_extra_blocks,
        .vort_api = "ZstdSourceSinkDecoder.init+pump",
        .reference_api = "ZSTD_DCtx_reset(session_only)+ZSTD_decompressStream",
        .iterations = options.iterations,
        .rounds = options.rounds,
        .warmup = options.warmup,
        .read_size = options.read_size,
        .write_size = options.write_size,
        .input_path = options.input_path.?,
        .encoded_input_path = options.encoded_path.?,
        .input_bytes = plain.len,
        .encoded_bytes = encoded.len,
        .input_sha256 = plain_sha[0..],
        .encoded_sha256 = wire_sha[0..],
        .reference_path = options.reference_path.?,
        .reference_version = runtime.version(),
        .loaded_shared_library_paths = libraries,
        .retained = .{
            .vort = .{
                .decoder = @sizeOf(vort.ZstdSourceSinkDecoder),
                .history = history_len,
                .staging = sizes.staging,
                .literal_page = entropy_page_len,
                .sequence_page = entropy_page_len,
            },
            .reference = .{ .context = context_bytes, .input_page = input_page.len, .output_page = output_page.len },
        },
        .callbacks = .{ .vort = vort_callbacks, .reference = reference_callbacks },
        .provenance = origin,
        .validation = .{ .output_per_batch = true, .guards_per_batch = true, .exact_counts_per_decode = true },
        .warmup_pairs = pairs[0..options.warmup],
        .pairs = pairs[options.warmup..],
    };
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try std.json.Stringify.value(report, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}
