//! Make object selection visible from Zig's actual test-runner root while
//! retaining the current compiler's ordinary test protocol and reporting.
pub const vort_internal_br_wide10_object = true;
const runner = @import("br_default_test_runner");
pub const std_options = runner.std_options;
pub const main = runner.main;
