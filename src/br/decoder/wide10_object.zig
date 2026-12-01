//! C boundary for one complete generic wide10 compressed payload. The object
//! owns its entire hot helper closure and never calls back into the facade.
const types = @import("decode_types.zig");
const abi = @import("wide10_abi.zig");
const kernel = @import("wide10_kernel.zig");
const FastReader = @import("../fast_bit_reader.zig").Reader;

pub export fn vort_br_decode_wide10(request_pointer: *anyopaque) callconv(.c) c_int {
    if (!isAligned(request_pointer, abi.Request))
        return @intFromEnum(abi.fromError(error.InvalidStreamState));
    const request: *const abi.Request = @ptrCast(@alignCast(request_pointer));
    processRequest(request) catch |err| return @intFromEnum(abi.fromError(err));
    return @intFromEnum(abi.Status.ok);
}

/// The caller checks this layout before passing opaque reader/header/lookup
/// pointers across independently compiled module boundaries.
pub export fn vort_br_decode_wide10_layout() callconv(.c) *const abi.Layout {
    return &abi.local_layout;
}

fn processRequest(request: *const abi.Request) types.Error!void {
    // These checks reject invalid opaque requests before committing any
    // payload state. Valid caller geometry retains the typed loop's original
    // decoding errors and partial reader/header/output/ring progress.
    if (!isAligned(request.reader, FastReader) or
        !isAligned(request.header, types.MinimalCompressedHeader) or
        !isAligned(request.literal_lookups, kernel.ExternalLiteralLookup) or
        request.window_bits < 10 or request.window_bits > 24 or
        request.meta_block_end > request.output_len)
        return error.InvalidStreamState;

    const reader: *FastReader = @ptrCast(@alignCast(request.reader));
    const header: *types.MinimalCompressedHeader = @ptrCast(@alignCast(request.header));
    const literal_lookups: [*]const kernel.ExternalLiteralLookup = @ptrCast(@alignCast(request.literal_lookups));
    if (request.written.* > request.meta_block_end or
        header.literal_tree_count == 0 or header.literal_tree_count > types.max_literal_context_trees or
        header.distance_tree_count == 0 or header.distance_tree_count > types.max_distance_context_trees or
        request.literal_lookup_count < header.literal_tree_count)
        return error.InvalidStreamState;

    return kernel.process(
        reader,
        request.output_ptr[0..request.output_len],
        request.written,
        request.meta_block_end,
        request.last_distances,
        @intCast(request.window_bits),
        header,
        literal_lookups[0..request.literal_lookup_count],
    );
}

fn isAligned(pointer: anytype, comptime Pointee: type) bool {
    return @intFromPtr(pointer) % @alignOf(Pointee) == 0;
}
