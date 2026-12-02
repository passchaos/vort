//! Output publication must preserve every borrowed workspace and dictionary.
const core = @import("../../core.zig");
const stable = @import("../decode/stable_output.zig");
const admission = @import("../decode/borrow_admission.zig");

pub fn validateRegions(destination: []const u8, regions: []const []const u8) core.Error!void {
    for (regions) |region| try stable.validateAlias(destination, region);
}

pub fn validateWorkspace(destination: []const u8, workspace: anytype) core.Error!void {
    try validateRegions(destination, &.{ workspace.history, workspace.staging, workspace.literal_page, workspace.sequence_page });
}

/// Share the complete borrowed-dictionary/catalog admission with contiguous
/// decoding, including descriptors and inactive entries needed by later frames.
pub fn validateOptions(destination: []const u8, options: anytype) core.Error!void {
    return admission.validateOptions(destination, options);
}

pub fn validateOperation(destination: []const u8, workspace: anytype, options: anytype) core.Error!void {
    try validateWorkspace(destination, workspace);
    try validateOptions(destination, options);
    inline for (.{ "history", "staging", "literal_page", "sequence_page" }) |field|
        try validateOptions(@field(workspace, field), options);
}
