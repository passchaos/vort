//! libzstd streaming baseline for the callback decoder benchmark.
const Runtime = @import("libzstd_runtime").Runtime;
const vort = @import("vort");

const InBuffer = extern struct { src: [*]const u8, size: usize, pos: usize = 0 };
const OutBuffer = extern struct { dst: [*]u8, size: usize, pos: usize = 0 };
const DecompressStream = *const fn (*anyopaque, *OutBuffer, *InBuffer) callconv(.c) usize;
const Reset = *const fn (*anyopaque, c_int) callconv(.c) usize;
const SizeofDCtx = *const fn (*const anyopaque) callconv(.c) usize;
const DStreamOutSize = *const fn () callconv(.c) usize;
const GetErrorCode = *const fn (usize) callconv(.c) c_uint;

const session_only = 1; // ZSTD_reset_session_only
const checksum_wrong = 22; // ZSTD_error_checksum_wrong

pub const Result = struct {
    input_read: u64,
    output_written: u64,
};

pub const Reference = struct {
    runtime: *Runtime,
    context: *anyopaque,
    decompress_stream: DecompressStream,
    reset: Reset,
    sizeof_dctx: SizeofDCtx,
    dstream_out_size: DStreamOutSize,
    get_error_code: GetErrorCode,

    /// The runtime must outlive the retained DCtx.
    pub fn init(runtime: *Runtime) !Reference {
        const library = &runtime.library;
        const decompress_stream = library.lookup(DecompressStream, "ZSTD_decompressStream") orelse return error.ReferenceUnavailable;
        const reset = library.lookup(Reset, "ZSTD_DCtx_reset") orelse return error.ReferenceUnavailable;
        const sizeof_dctx = library.lookup(SizeofDCtx, "ZSTD_sizeof_DCtx") orelse return error.ReferenceUnavailable;
        const dstream_out_size = library.lookup(DStreamOutSize, "ZSTD_DStreamOutSize") orelse return error.ReferenceUnavailable;
        const get_error_code = library.lookup(GetErrorCode, "ZSTD_getErrorCode") orelse return error.ReferenceUnavailable;
        return .{
            .runtime = runtime,
            .context = runtime.create_dctx() orelse return error.ReferenceUnavailable,
            .decompress_stream = decompress_stream,
            .reset = reset,
            .sizeof_dctx = sizeof_dctx,
            .dstream_out_size = dstream_out_size,
            .get_error_code = get_error_code,
        };
    }

    pub fn deinit(self: *Reference) void {
        _ = self.runtime.free_dctx(self.context);
        self.* = undefined;
    }

    pub fn contextBytes(self: *const Reference) usize {
        return self.sizeof_dctx(self.context);
    }

    pub fn outCapacity(self: *const Reference) usize {
        return self.dstream_out_size();
    }

    /// Decode the source from offset zero into the sink from offset zero.
    /// The caller lends disjoint input and output pages for this call and owns
    /// sink finalization, as with ZstdSourceSinkDecoder.pump.
    pub fn decode(
        self: *Reference,
        source: vort.ByteSource,
        sink: vort.ByteSink,
        input_page: []u8,
        output_page: []u8,
    ) !Result {
        const reset_status = self.reset(self.context, session_only);
        if (self.runtime.is_error(reset_status) != 0) return error.ReferenceDecodeFailed;
        if (input_page.len == 0 or output_page.len == 0) return error.InvalidBufferSize;
        if (source.max_read_size == 0) return error.SourceReadFailed;
        if (sink.max_write_size == 0) return error.SinkWriteFailed;

        const resident_bytes = source.residentBacking();
        var result: Result = .{ .input_read = 0, .output_written = 0 };
        var input: InBuffer = .{ .src = input_page.ptr, .size = 0 };
        var status: usize = 0;
        var may_have_output = false;
        while (true) {
            // Preserve every unconsumed byte. Once a page is consumed, drain
            // any pending output before issuing another source callback.
            if (input.pos == input.size and !may_have_output) {
                const remaining = source.len - result.input_read;
                if (remaining == 0) {
                    if (status != 0) return error.TruncatedFrame;
                    return result;
                }
                const requested: usize = @intCast(@min(remaining, @min(input_page.len, source.max_read_size)));
                const read = if (resident_bytes) |bytes| resident: {
                    input.src = bytes[@intCast(result.input_read)..][0..requested].ptr;
                    break :resident requested;
                } else try source.read_at(source.context, result.input_read, input_page[0..requested]);
                if (read == 0) return error.TruncatedFrame;
                if (read > requested) return error.SourceReadFailed;
                result.input_read += read;
                input.size = read;
                input.pos = 0;
            }

            const previous_input_pos = input.pos;
            var output: OutBuffer = .{ .dst = output_page.ptr, .size = output_page.len };
            status = self.decompress_stream(self.context, &output, &input);
            if (self.runtime.is_error(status) != 0) {
                return if (self.get_error_code(status) == checksum_wrong)
                    error.ChecksumMismatch
                else
                    error.ReferenceDecodeFailed;
            }
            if (output.pos != 0) {
                try sink.writeExact(result.output_written, output_page[0..output.pos]);
                result.output_written += output.pos;
            }
            if (status != 0 and input.pos < input.size and input.pos == previous_input_pos and output.pos == 0)
                return error.ReferenceDecodeFailed;
            may_have_output = status != 0 and output.pos == output.size;
        }
    }
};
