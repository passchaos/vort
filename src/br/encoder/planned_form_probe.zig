//! Test-only counters for the incremental planned encoder's command/distance
//! form counts. Production builds keep zero counts and no mutable probe state.
const builtin = @import("builtin");

pub var meta_block_calls: usize = 0;
pub var enhanced_forms: usize = 0;
pub var adaptive_forms: usize = 0;
pub var joint_forms: usize = 0;
pub var recent_forms: usize = 0;
pub var fixed_split_forms: usize = 0;
pub var adaptive_split_forms: usize = 0;

pub const Probe = if (builtin.is_test) struct {
    pub const Counts = struct {
        calls: usize,
        enhanced: usize,
        adaptive: usize,
        joint: usize,
        recent: usize,
        fixed_splits: usize,
        adaptive_splits: usize,
    };
    pub fn reset() void {
        meta_block_calls = 0;
        enhanced_forms = 0;
        adaptive_forms = 0;
        joint_forms = 0;
        recent_forms = 0;
        fixed_split_forms = 0;
        adaptive_split_forms = 0;
    }
    pub fn counts() Counts {
        return .{
            .calls = meta_block_calls,
            .enhanced = enhanced_forms,
            .adaptive = adaptive_forms,
            .joint = joint_forms,
            .recent = recent_forms,
            .fixed_splits = fixed_split_forms,
            .adaptive_splits = adaptive_split_forms,
        };
    }
} else struct {
    pub const Counts = struct {
        calls: usize = 0,
        enhanced: usize = 0,
        adaptive: usize = 0,
        joint: usize = 0,
        recent: usize = 0,
        fixed_splits: usize = 0,
        adaptive_splits: usize = 0,
    };
    pub fn reset() void {}
    pub fn counts() Counts {
        return .{};
    }
};
