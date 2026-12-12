//! Measure matched serial encoding with copied or stable caller input.
const std = @import("std");
const zstd = @import("vort_zstd");
const provenance = @import("benchmark_provenance");

const Encoder = zstd.NativeIncrementalFrameEncoder;
const Selection = enum { fast, raw };
const Lifecycle = enum { cold, reused };
const output_chunk = 64 * 1024;
const block_size = 128 * 1024;
const window_log = 19;

const Config = struct {
    path: []const u8 = "",
    input_len: usize = 0,
    input_chunk: usize = 0,
    selection: Selection = .fast,
    lifecycle: Lifecycle = .cold,
    iterations: usize = 0,
    pairs: usize = 0,
    warmup: usize = 0,

    fn parse(args: *std.process.Args.Iterator) !Config {
        var config: Config = .{};
        while (args.next()) |flag| {
            const value = args.next() orelse return error.MissingValue;
            if (std.mem.eql(u8, flag, "--input")) {
                config.path = value;
            } else if (std.mem.eql(u8, flag, "--input-len")) {
                config.input_len = try std.fmt.parseInt(usize, value, 10);
            } else if (std.mem.eql(u8, flag, "--input-chunk")) {
                config.input_chunk = try std.fmt.parseInt(usize, value, 10);
            } else if (std.mem.eql(u8, flag, "--selection")) {
                config.selection = std.meta.stringToEnum(Selection, value) orelse return error.InvalidSelection;
            } else if (std.mem.eql(u8, flag, "--lifecycle")) {
                config.lifecycle = std.meta.stringToEnum(Lifecycle, value) orelse return error.InvalidLifecycle;
            } else if (std.mem.eql(u8, flag, "--iterations")) {
                config.iterations = try std.fmt.parseInt(usize, value, 10);
            } else if (std.mem.eql(u8, flag, "--pairs")) {
                config.pairs = try std.fmt.parseInt(usize, value, 10);
            } else if (std.mem.eql(u8, flag, "--warmup")) {
                config.warmup = try std.fmt.parseInt(usize, value, 10);
            } else return error.UnknownArgument;
        }
        if (config.path.len == 0 or config.input_len == 0 or config.input_chunk == 0 or
            config.iterations == 0 or config.pairs == 0 or config.pairs % 2 != 0) return error.InvalidConfiguration;
        return config;
    }
};

const Pair = struct { order: []const u8, copy_ns: u64, stable_ns: u64 };
const Resources = struct { peak: usize, block: usize, history: usize };

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, allocator);
    defer args.deinit();
    _ = args.next();
    const config = try Config.parse(&args);
    const input = try allocator.alloc(u8, config.input_len);
    defer allocator.free(input);
    {
        const file = try std.Io.Dir.cwd().openFile(init.io, config.path, .{});
        defer file.close(init.io);
        var read_buffer: [16 * 1024]u8 = undefined;
        var reader = file.readerStreaming(init.io, &read_buffer);
        try reader.interface.readSliceAll(input);
    }

    const options: zstd.NativeFrameOptions = .{
        .selection = switch (config.selection) {
            .fast => .fast_compressed,
            .raw => .raw_or_rle,
        },
        .window_log = window_log,
        .block_size_max = block_size,
        .content_checksum = true,
    };
    const bound = try zstd.encodedNativeFrameBoundWithOptions(input.len, options);
    const expected_storage = try allocator.alloc(u8, bound);
    defer allocator.free(expected_storage);
    const expected = blk: {
        var encoder = try Encoder.initExactSize(allocator, options, input.len);
        defer encoder.deinit();
        break :blk expected_storage[0..try drive(false, &encoder, input, config.input_chunk, expected_storage)];
    };
    const decoded = try zstd.decodeFrameAlloc(allocator, expected);
    defer allocator.free(decoded);
    if (!std.mem.eql(u8, decoded, input)) return error.RoundTripMismatch;

    const output = try allocator.alloc(u8, bound);
    defer allocator.free(output);
    const copy_resources = try resources(false, allocator, options, input, config.input_chunk, output, expected);
    const stable_resources = try resources(true, allocator, options, input, config.input_chunk, output, expected);
    var copy_encoder = try Encoder.initExactSize(allocator, options, input.len);
    defer copy_encoder.deinit();
    var stable_encoder = try Encoder.initExactSize(allocator, options, input.len);
    defer stable_encoder.deinit();
    const pairs = try allocator.alloc(Pair, config.pairs);
    defer allocator.free(pairs);
    for (0..config.warmup + config.pairs) |round| {
        const copy_first = round % 2 == 0;
        var pair: Pair = .{ .order = if (copy_first) "copy-first" else "stable-first", .copy_ns = 0, .stable_ns = 0 };
        if (copy_first) {
            pair.copy_ns = try measure(false, init.io, allocator, config, options, &copy_encoder, input, output, expected);
            pair.stable_ns = try measure(true, init.io, allocator, config, options, &stable_encoder, input, output, expected);
        } else {
            pair.stable_ns = try measure(true, init.io, allocator, config, options, &stable_encoder, input, output, expected);
            pair.copy_ns = try measure(false, init.io, allocator, config, options, &copy_encoder, input, output, expected);
        }
        if (round >= config.warmup) pairs[round - config.warmup] = pair;
    }

    const info = try provenance.capture(init.io, allocator, init.minimal.args, "single");
    defer info.deinit(allocator);
    const input_hash = provenance.sha256Hex(input);
    const wire_hash = provenance.sha256Hex(expected);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    try std.json.Stringify.value(.{
        .schema = "vort.zstd.stable_input.v1",
        .input_len = input.len,
        .input_chunk = config.input_chunk,
        .output_chunk = output_chunk,
        .window_log = window_log,
        .block_size = block_size,
        .content_checksum = true,
        .content_size = true,
        .selection = config.selection,
        .lifecycle = config.lifecycle,
        .iterations = config.iterations,
        .warmup = config.warmup,
        .input_sha256 = &input_hash,
        .wire_sha256 = &wire_hash,
        .wire_len = expected.len,
        .copy_peak_bytes = copy_resources.peak,
        .stable_peak_bytes = stable_resources.peak,
        .copy_block_capacity = copy_resources.block,
        .stable_block_capacity = stable_resources.block,
        .copy_history_capacity = copy_resources.history,
        .stable_history_capacity = stable_resources.history,
        .pairs = pairs,
        .provenance = info,
    }, .{}, &stdout.interface);
    try stdout.interface.writeByte('\n');
    try stdout.interface.flush();
}

fn drive(comptime stable: bool, encoder: *Encoder, input: []const u8, chunk: usize, output: []u8) !usize {
    if (stable) try encoder.bindStableInput(input);
    var available = @min(chunk, input.len);
    var consumed: usize = 0;
    var written: usize = 0;
    while (true) {
        const directive: Encoder.Directive = if (available == input.len) .end else .@"continue";
        const room = output[written..][0..@min(output_chunk, output.len - written)];
        const step = if (stable)
            try encoder.stepStableInput(available, room, directive)
        else
            try encoder.stepWithDirective(input[consumed..available], room, directive);
        consumed += step.progress.input_read;
        written += step.progress.output_written;
        switch (step.status) {
            .done => {
                if (consumed != input.len) return error.IncorrectInputProgress;
                return written;
            },
            .need_input => {
                if (consumed != available or available == input.len) return error.IncorrectInputProgress;
                available += @min(chunk, input.len - available);
            },
            .need_output => if (step.progress.input_read == 0 and step.progress.output_written == 0) return error.EncoderStalled,
        }
    }
}

fn resources(comptime stable: bool, allocator: std.mem.Allocator, options: zstd.NativeFrameOptions, input: []const u8, chunk: usize, output: []u8, expected: []const u8) !Resources {
    var result: Resources = undefined;
    var profile: zstd.EncodeMemoryProfile = .{};
    {
        var profiled = options;
        profiled.memory_profile = &profile;
        var encoder = try Encoder.initExactSize(allocator, profiled, input.len);
        defer encoder.deinit();
        const len = try drive(stable, &encoder, input, chunk, output);
        if (!std.mem.eql(u8, output[0..len], expected)) return error.ProfiledWireMismatch;
        result.block = encoder.block.capacity;
        result.history = encoder.history.bytes.capacity;
    }
    if (!profile.available or profile.live_requested_bytes != 0) return error.InvalidMemoryProfile;
    result.peak = profile.peak_requested_bytes;
    return result;
}

fn measure(comptime stable: bool, io: std.Io, allocator: std.mem.Allocator, config: Config, options: zstd.NativeFrameOptions, encoder: *Encoder, input: []const u8, output: []u8, expected: []const u8) !u64 {
    const start = std.Io.Clock.awake.now(io);
    if (config.lifecycle == .cold) {
        for (0..config.iterations) |_| {
            var fresh = try Encoder.initExactSize(allocator, options, input.len);
            defer fresh.deinit();
            if (try drive(stable, &fresh, input, config.input_chunk, output) != expected.len) return error.TimedWireLengthMismatch;
        }
    } else {
        for (0..config.iterations) |_| {
            encoder.resetSession();
            if (try drive(stable, encoder, input, config.input_chunk, output) != expected.len) return error.TimedWireLengthMismatch;
        }
    }
    const elapsed = start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds;
    if (elapsed <= 0) return error.InvalidClock;
    if (!std.mem.eql(u8, output[0..expected.len], expected)) return error.TimedWireMismatch;
    return @intCast(elapsed);
}
