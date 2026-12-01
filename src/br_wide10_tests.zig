//! Test root must select and link the independently compiled executor object.
pub const vort_internal_br_wide10_object = true;
const Codec = @import("br.zig");

test "Brotli wide10 linked object contracts" {
    try @import("br/decoder/wide10_tests.zig").contracts(Codec);
}
