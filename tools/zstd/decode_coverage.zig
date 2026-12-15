//! Instrumented decoder diagnostics. This executable supplies no performance evidence.
const std = @import("std");
const builtin = @import("builtin");
const vort = @import("vort");
const benchmark_provenance = @import("benchmark_provenance");
const files = @import("decode_coverage/files.zig");
const cov = vort.zstd.DecodeCoverage;

pub const vort_zstd_decode_coverage = true;
var active: ?*cov.Recorder = null;

pub fn vortZstdCoverageRecord(event: cov.Event) void {
    if (active) |recorder| recorder.record(event);
}

const max_file_input_size = 256 * 1024 * 1024;
const max_record_limit = 1024 * 1024;
const guard_bytes = 64;
const guard_value: u8 = 0xa5;
const Lifecycle = enum { cold, prepared };

const Options = struct {
    input_path: ?[]const u8 = null,
    encoded_input_path: ?[]const u8 = null,
    output_path: ?[]const u8 = null,
    lifecycle: Lifecycle = .cold,
    max_records: usize = 4096,
    help: bool = false,
};

const Validation = struct {
    written: ?usize,
    decode_error: ?[]const u8,
    written_exact: bool,
    output_matches_expected: bool,
    prefix_guard_unchanged: bool,
    suffix_guard_unchanged: bool,
    input_unchanged: bool,
    encoded_input_unchanged: bool,

    fn valid(self: Validation) bool {
        return self.decode_error == null and self.written_exact and self.output_matches_expected and
            self.prefix_guard_unchanged and self.suffix_guard_unchanged and
            self.input_unchanged and self.encoded_input_unchanged;
    }
};

pub fn main(init: std.process.Init) !u8 {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.next();
    const options = try parseOptions(&args);
    if (options.help) {
        try writeStdout(init.io,
            \\Usage: vort-zstd-decode-coverage --input PATH --encoded-input PATH
            \\       [--lifecycle cold|prepared] [--output PATH] [--max-records N]
            \\Reads frozen expected output and encoded input; never recompresses.
            \\Each input is limited to 256 MiB. Record capacity defaults to 4096,
            \\and may be 0 through 1048576. JSON goes to stdout unless --output is set.
            \\An incomplete diagnostic retains captured records and exits with status 1.
            \\Instrumented diagnostics exclude timing, throughput and performance claims.
            \\
        );
        return 0;
    }

    const executable_path = try std.process.executablePathAlloc(init.io, init.gpa);
    defer init.gpa.free(executable_path);
    const protected_paths = [_][]const u8{ options.input_path.?, options.encoded_input_path.?, executable_path };
    try files.rejectOutputAliases(init.io, init.gpa, options.output_path, &protected_paths);

    const input = try std.Io.Dir.cwd().readFileAlloc(init.io, options.input_path.?, init.gpa, .limited(max_file_input_size));
    defer init.gpa.free(input);
    const encoded = try std.Io.Dir.cwd().readFileAlloc(init.io, options.encoded_input_path.?, init.gpa, .limited(max_file_input_size));
    defer init.gpa.free(encoded);
    const original_input = try init.gpa.dupe(u8, input);
    defer init.gpa.free(original_input);
    const original_encoded = try init.gpa.dupe(u8, encoded);
    defer init.gpa.free(original_encoded);
    const guarded = try init.gpa.alloc(u8, input.len + guard_bytes * 2);
    defer init.gpa.free(guarded);
    const destination = guarded[guard_bytes .. guard_bytes + input.len];
    resetDestination(guarded);

    // Allocate recorder storage before either lifecycle. Recording never allocates.
    const storage = try init.gpa.alloc(cov.Record, options.max_records);
    defer init.gpa.free(storage);
    var recorder = cov.Recorder.init(storage, encoded);
    const provenance = try benchmark_provenance.capture(init.io, init.gpa, init.minimal.args, "single");
    defer provenance.deinit(init.gpa);
    const input_sha256 = benchmark_provenance.sha256Hex(original_input);
    const encoded_sha256 = benchmark_provenance.sha256Hex(original_encoded);

    var priming: ?Validation = null;
    var recorded: ?Validation = null;
    switch (options.lifecycle) {
        .cold => {
            recorded = recordDecode(null, &recorder, input, encoded, original_input, original_encoded, guarded);
        },
        .prepared => {
            var decoder = vort.ZstdNativeFrameDecoder.init(init.gpa);
            defer decoder.deinit();
            active = null;
            priming = validate(decoder.decodeIntoSlice(encoded, destination), input, encoded, original_input, original_encoded, guarded);
            if (priming.?.valid()) {
                resetDestination(guarded);
                recorded = recordDecode(&decoder, &recorder, input, encoded, original_input, original_encoded, guarded);
            }
        },
    }

    var unfinished_attempts: usize = 0;
    for (recorder.records()) |record| {
        // A declined optimized route is terminal; its fallback may still decode correctly.
        if (record.route == .attempt) unfinished_attempts += 1;
    }
    const observer_complete = recorder.dropped == 0 and recorder.orphan_events == 0 and
        unfinished_attempts == 0 and recorder.current == null and recorder.tail == null;
    const executable_identity_available = isSha256(provenance.executable_sha256);
    const complete = observer_complete and executable_identity_available and
        (if (priming) |value| value.valid() else true) and
        (if (recorded) |value| value.valid() else false);
    const decoded_sha256 = benchmark_provenance.sha256Hex(destination);

    const report = .{
        .schema_version = @as(u8, 1),
        .diagnostic = "vort-zstd-decode-coverage",
        .scope = "One instrumented public decoder call: actual LargeFour Huffman calls and five named sequence executor acceptances; ordinals are Huffman-call ordinals, sequence_counts are accepted implementation calls; X2 internal reservoirs and other routes are outside scope; prepared priming is unrecorded",
        .performance_claim = false,
        .performance_notice = "Diagnostic instrumentation excludes timing, throughput and performance claims",
        .complete = complete,
        .lifecycle = options.lifecycle,
        .input_path = options.input_path.?,
        .encoded_input_path = options.encoded_input_path.?,
        .input_bytes = input.len,
        .encoded_bytes = encoded.len,
        .input_sha256 = input_sha256[0..],
        .encoded_sha256 = encoded_sha256[0..],
        .decoded_sha256 = decoded_sha256[0..],
        .executable_sha256 = provenance.executable_sha256,
        .executable_identity_available = executable_identity_available,
        .codec_threads = @as(u8, 1),
        .compile_single_threaded = builtin.single_threaded,
        .input_limit_bytes = max_file_input_size,
        .guard_bytes = guard_bytes,
        .validation_scope = "Full output byte equality, exact written count, both 64-byte guards and both original input byte snapshots after every decode",
        .priming_decode_count = @as(u8, if (priming != null) 1 else 0),
        .recorded_decode_count = @as(u8, if (recorded != null) 1 else 0),
        .priming_validation = priming,
        .validation = recorded,
        .observer_complete = observer_complete,
        .record_capacity = storage.len,
        .record_storage_bytes = storage.len * @sizeOf(cov.Record),
        .record_count = recorder.count,
        .dropped = recorder.dropped,
        .orphan_events = recorder.orphan_events,
        .unfinished_attempts = unfinished_attempts,
        .active_attempt = recorder.current,
        .active_tail = recorder.tail,
        .sequence_path_order = [_][]const u8{ "medium", "compact", "dense", "wide", "generic" },
        .sequence_counts = recorder.sequence_counts,
        .sequence_paths = .{
            .medium = recorder.sequence_counts[@intFromEnum(cov.SequencePath.medium)],
            .compact = recorder.sequence_counts[@intFromEnum(cov.SequencePath.compact)],
            .dense = recorder.sequence_counts[@intFromEnum(cov.SequencePath.dense)],
            .wide = recorder.sequence_counts[@intFromEnum(cov.SequencePath.wide)],
            .generic = recorder.sequence_counts[@intFromEnum(cov.SequencePath.generic)],
        },
        .records = recorder.records(),
        .provenance = provenance,
    };
    var json = std.Io.Writer.Allocating.init(init.gpa);
    defer json.deinit();
    try std.json.Stringify.value(report, .{ .whitespace = .indent_2 }, &json.writer);
    try json.writer.writeByte('\n');
    if (options.output_path) |path| {
        try files.rejectOutputAliases(init.io, init.gpa, path, &protected_paths);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = json.written() });
    } else {
        try writeStdout(init.io, json.written());
    }
    return if (complete) 0 else 1;
}

fn recordDecode(
    decoder: ?*vort.ZstdNativeFrameDecoder,
    recorder: *cov.Recorder,
    input: []const u8,
    encoded: []const u8,
    original_input: []const u8,
    original_encoded: []const u8,
    guarded: []u8,
) Validation {
    const destination = guarded[guard_bytes .. guarded.len - guard_bytes];
    active = recorder;
    defer active = null;
    const outcome = if (decoder) |prepared|
        prepared.decodeIntoSlice(encoded, destination)
    else
        vort.zstdDecodeFrameInto(encoded, destination);
    return validate(outcome, input, encoded, original_input, original_encoded, guarded);
}

fn validate(
    outcome: anyerror!usize,
    input: []const u8,
    encoded: []const u8,
    original_input: []const u8,
    original_encoded: []const u8,
    guarded: []const u8,
) Validation {
    var written: ?usize = null;
    var failure: ?[]const u8 = null;
    if (outcome) |count| written = count else |err| failure = @errorName(err);
    return .{
        .written = written,
        .decode_error = failure,
        .written_exact = if (written) |count| count == original_input.len else false,
        .output_matches_expected = std.mem.eql(u8, original_input, guarded[guard_bytes .. guarded.len - guard_bytes]),
        .prefix_guard_unchanged = allEqual(guarded[0..guard_bytes], guard_value),
        .suffix_guard_unchanged = allEqual(guarded[guarded.len - guard_bytes ..], guard_value),
        .input_unchanged = std.mem.eql(u8, input, original_input),
        .encoded_input_unchanged = std.mem.eql(u8, encoded, original_encoded),
    };
}

fn resetDestination(guarded: []u8) void {
    @memset(guarded, guard_value);
    @memset(guarded[guard_bytes .. guarded.len - guard_bytes], 0xcc);
}

fn allEqual(bytes: []const u8, value: u8) bool {
    for (bytes) |byte| if (byte != value) return false;
    return true;
}

fn isSha256(bytes: []const u8) bool {
    if (bytes.len != 64) return false;
    for (bytes) |byte| if (!std.ascii.isHex(byte)) return false;
    return true;
}

fn writeStdout(io: std.Io, bytes: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &buffer);
    try stdout.interface.writeAll(bytes);
    try stdout.interface.flush();
}

fn parseOptions(args: *std.process.Args.Iterator) !Options {
    var options: Options = .{};
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--help")) {
            options.help = true;
        } else if (std.mem.eql(u8, arg, "--input")) {
            if (options.input_path != null) return error.DuplicateArgument;
            options.input_path = args.next() orelse return error.MissingInputPath;
        } else if (std.mem.eql(u8, arg, "--encoded-input")) {
            if (options.encoded_input_path != null) return error.DuplicateArgument;
            options.encoded_input_path = args.next() orelse return error.MissingEncodedInputPath;
        } else if (std.mem.eql(u8, arg, "--output")) {
            if (options.output_path != null) return error.DuplicateArgument;
            options.output_path = args.next() orelse return error.MissingOutputPath;
        } else if (std.mem.eql(u8, arg, "--lifecycle")) {
            options.lifecycle = std.meta.stringToEnum(Lifecycle, args.next() orelse return error.MissingLifecycle) orelse
                return error.InvalidLifecycle;
        } else if (std.mem.eql(u8, arg, "--max-records")) {
            options.max_records = try std.fmt.parseInt(usize, args.next() orelse return error.MissingRecordLimit, 10);
            if (options.max_records > max_record_limit) return error.RecordLimitTooLarge;
        } else {
            return error.UnknownArgument;
        }
    }
    if (!options.help) {
        if (options.input_path == null) return error.MissingInputPath;
        if (options.encoded_input_path == null) return error.MissingEncodedInputPath;
        if (options.input_path.?.len == 0 or options.encoded_input_path.?.len == 0) return error.EmptyInputPath;
        if (options.output_path) |path| if (path.len == 0) return error.EmptyOutputPath;
    }
    return options;
}
