//! Source-root shim for the independently compiled Brotli wide10 executor.
const object = @import("br/decoder/wide10_object.zig");

comptime {
    _ = object.vort_br_decode_wide10;
    _ = object.vort_br_decode_wide10_layout;
}
