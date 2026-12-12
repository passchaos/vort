//! Common short-read and publication assertions for real Brotli Source inputs.
const std = @import("std");
const vort = @import("vort");
const fixture = @import("source_decode_fixture.zig");

pub const Coverage = struct {
    progressive_full: usize = 0,
    progressive_truncated: usize = 0,
    verified_full: usize = 0,
    verified_truncated: usize = 0,
    history_refusals: usize = 0,
    window_opt_in_refusals: usize = 0,
    window_limit_refusals: usize = 0,
    short_reads: usize = 0,
};

pub const Case = struct {
    wire: []const u8,
    plain: []const u8,
    raw_dictionary: ?[]const u8 = null,
    decode: vort.BrotliDecodeOptions = .{},
    end: union(enum) { complete, truncated: usize, history_exhausted, window_opt_in, window_limit } = .complete,
};

pub fn check(
    allocator: std.mem.Allocator,
    history: []u8,
    stage: []u8,
    input_case: Case,
    schedule: fixture.Schedule,
    coverage: *Coverage,
) !void {
    const wire = input_case.wire;
    const plain = input_case.plain;
    const offered = if (input_case.end == .truncated) input_case.end.truncated else wire.len;
    inline for (.{ vort.BrotliSourceDecoder, vort.BrotliCopySourceDecoder }) |Decoder| {
        const owned = Decoder == vort.BrotliSourceDecoder;
        inline for (.{ false, true }) |verified| {
            errdefer std.log.err("Brotli Source schedule={s} end={s} history={d} bytes={d}/{d} owned={} verified={}", .{
                @tagName(schedule), @tagName(input_case.end), history.len, offered, wire.len, owned, verified,
            });
            const storage = if (owned) allocator else history;
            var scratch: [257]u8 = undefined;
            var input: fixture.Input = .{ .bytes = wire[0..offered], .schedule = schedule, .fail_at = null };
            var source = input.source();
            // Retain the full logical length, with the callback enforcing the
            // selected input range even when a short read could hide an overrun.
            source.len = fixture.input_offset + wire.len;
            var output: fixture.Output = .{ .expected = plain, .schedule = schedule, .fail_at = null };
            if (verified) output.input_boundary = .{ .source = &input, .len = wire.len };
            var options: Decoder.Options = .{
                .input_offset = fixture.input_offset,
                .input_len = offered,
                .output_offset = fixture.output_offset,
                .decode = .{
                    .max_output_len = plain.len,
                    .retry_output_limits = input_case.end == .history_exhausted or input_case.end == .window_limit,
                    .decode = input_case.decode,
                },
            };
            if (owned) options.decode.max_history_len = history.len;
            var decoder = if (verified)
                try Decoder.initVerified(options, storage, &scratch, stage)
            else
                try Decoder.init(options, storage, &scratch);
            defer decoder.deinit();
            if (input_case.raw_dictionary) |dictionary| try decoder.attachRawDictionary(dictionary);

            const result = decoder.pump(source, output.sink());
            const snapshot = decoder.snapshot();
            if (snapshot.input_read > input.delivered or snapshot.output_written != output.written)
                return error.SourceCorpusProgress;
            if ((input_case.end == .complete or input_case.end == .truncated) and
                (input.delivered != offered or snapshot.input_read != offered))
                return error.SourceCorpusProgress;

            const failure: ?Decoder.Error = switch (input_case.end) {
                .complete => null,
                .truncated => error.TruncatedFrame,
                .history_exhausted => if (owned) error.OutputLimitExceeded else error.InvalidMatch,
                .window_opt_in => error.CorruptFrame,
                .window_limit => error.OutputLimitExceeded,
            };
            if (failure) |expected| {
                try expectFailure(result, expected);
                if (snapshot.done or (verified and (output.attempts != 0 or snapshot.pending_output != 0)) or
                    decoder.outputLimitFailure() != null)
                    return error.SourceCorpusFailedOutput;
                const reads = input.attempts;
                const writes = output.attempts;
                try expectFailure(decoder.pump(source, output.sink()), expected);
                if (input.attempts != reads or output.attempts != writes or !std.meta.eql(snapshot, decoder.snapshot()))
                    return error.SourceCorpusFailedProgress;
                switch (input_case.end) {
                    .complete => unreachable,
                    .truncated => {
                        if (verified) coverage.verified_truncated += 1 else coverage.progressive_truncated += 1;
                    },
                    .history_exhausted => coverage.history_refusals += 1,
                    .window_opt_in, .window_limit => {
                        const header_len: vort.StreamCount = if (input_case.end == .window_opt_in) 1 else 2;
                        if (snapshot.input_read != header_len or snapshot.decoded_output != 0 or output.attempts != 0)
                            return error.SourceWindowRefusalProgress;
                        if (input_case.end == .window_opt_in) coverage.window_opt_in_refusals += 1 else coverage.window_limit_refusals += 1;
                    },
                }
            } else {
                const done = try result;
                if (done.input_read != wire.len or done.next_input_offset != fixture.input_offset + wire.len or
                    done.output_written != plain.len or done.next_output_offset != fixture.output_offset + plain.len or
                    output.written != plain.len or !snapshot.done or snapshot.pending_output != 0)
                    return error.SourceCorpusBoundary;
                if (verified) coverage.verified_full += 1 else coverage.progressive_full += 1;
            }
            coverage.short_reads += input.short_reads;
        }
    }
}

fn expectFailure(result: anytype, expected: anyerror) !void {
    if (result) |_| {
        return error.SourceAcceptedInvalidInput;
    } else |err| {
        if (err != expected) return err;
    }
}
