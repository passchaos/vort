const std = @import("std");

pub fn register(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    vort_mod_releasefast: *std.Build.Module,
    benchmark_provenance_mod: *std.Build.Module,
) *std.Build.Step.Compile {
    const executable = b.addExecutable(.{
        .name = "vort-zstd-decode-coverage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/zstd/decode_coverage.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .single_threaded = true,
            .link_libc = true,
            .imports = &.{
                .{ .name = "vort", .module = vort_mod_releasefast },
                .{ .name = "benchmark_provenance", .module = benchmark_provenance_mod },
            },
        }),
    });
    const install = b.addInstallArtifact(executable, .{});
    b.step("build-zstd-decode-coverage", "Build instrumented Zstd decode diagnostics without performance claims")
        .dependOn(&install.step);
    const run = b.addRunArtifact(executable);
    if (b.args) |args| run.addArgs(args);
    b.step("run-zstd-decode-coverage", "Record Zstd decode route coverage on frozen input files")
        .dependOn(&run.step);
    return executable;
}
