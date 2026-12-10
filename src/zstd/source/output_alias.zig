//! Output publication must preserve every borrowed workspace and dictionary.
const core = @import("../../core.zig");
const stable = @import("../decode/stable_output.zig");
const dictionary_borrows = @import("../decode/dictionary_borrows.zig");

pub fn validateRegions(destination: []const u8, regions: []const []const u8) core.Error!void {
    for (regions) |region| try stable.validateAlias(destination, region);
}

pub fn validateWorkspace(destination: []const u8, workspace: anytype) core.Error!void {
    try validateRegions(destination, &.{ workspace.history, workspace.staging, workspace.literal_page, workspace.sequence_page, workspace.legacy });
}

/// Validate the complete configured catalog before an earlier frame can
/// overwrite a dictionary or a descriptor needed by a later frame.
pub fn validateOptions(destination: []const u8, options: anytype) core.Error!void {
    if (try dictionary_borrows.overlapsOptions(destination, options)) return error.InvalidBlockPlan;
}

pub fn validateOperation(destination: []const u8, workspace: anytype, options: anytype) core.Error!void {
    try validateWorkspace(destination, workspace);
    try validateOptions(destination, options);
    inline for (.{ "history", "staging", "literal_page", "sequence_page", "legacy" }) |field|
        try validateOptions(@field(workspace, field), options);
}
