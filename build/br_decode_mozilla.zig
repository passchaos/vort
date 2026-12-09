const std = @import("std");

pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, br: *std.Build.Module) void {
    const sampling = b.createModule(.{
        .root_source_file = b.path("tools/decode/sampling.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });
    const probe = b.addExecutable(.{
        .name = "vort-br-header-profile",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/header_profile.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{
                .{ .name = "br", .module = br },
                .{ .name = "sampling", .module = sampling },
            },
        }),
    });
    b.step("build-br-header-profile", "Build aggregate multi-block Brotli header diagnostics")
        .dependOn(&b.addInstallArtifact(probe, .{}).step);
    const run = b.addRunArtifact(probe);
    if (b.args) |args| run.addArgs(args);
    b.step("run-br-header-profile", "Profile existing Brotli headers outside whole-codec timing")
        .dependOn(&run.step);

    const safe_br = b.createModule(.{
        .root_source_file = b.path("src/br.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    const safe_sampling = b.createModule(.{
        .root_source_file = b.path("tools/decode/sampling.zig"),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    const tests = b.addTest(.{
        .name = "vort-br-header-profile-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/header_profile.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "br", .module = safe_br },
                .{ .name = "sampling", .module = safe_sampling },
            },
        }),
        .filters = &.{"Mozilla header diagnostic"},
    });
    b.step("test-br-header-profile", "Test diagnostic options and work limits")
        .dependOn(&b.addRunArtifact(tests).step);

    const counts = b.addExecutable(.{
        .name = "vort-br-payload-counts",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/payload_counts.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{
                .{ .name = "br", .module = br },
                .{ .name = "sampling", .module = sampling },
            },
        }),
    });
    b.step("build-br-payload-counts", "Build whole-stream Brotli payload counter diagnostics")
        .dependOn(&b.addInstallArtifact(counts, .{}).step);
    const counts_run = b.addRunArtifact(counts);
    if (b.args) |args| counts_run.addArgs(args);
    b.step("run-br-payload-counts", "Inspect existing Brotli commands without timing")
        .dependOn(&counts_run.step);
    const counts_tests = b.addTest(.{
        .name = "vort-br-payload-counts-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/payload_counts.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "br", .module = safe_br },
                .{ .name = "sampling", .module = safe_sampling },
            },
        }),
        .filters = &.{"Mozilla payload counts"},
    });
    b.step("test-br-payload-counts", "Test payload diagnostic paths and output sizes")
        .dependOn(&b.addRunArtifact(counts_tests).step);

    const distance_shape = b.addExecutable(.{
        .name = "vort-br-distance-shape",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/distance_shape_probe.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{
                .{ .name = "br", .module = br },
            },
        }),
    });
    b.step("build-br-distance-shape", "Build Brotli distance plane shape diagnostics")
        .dependOn(&b.addInstallArtifact(distance_shape, .{}).step);
    const distance_shape_run = b.addRunArtifact(distance_shape);
    if (b.args) |args| distance_shape_run.addArgs(args);
    b.step("run-br-distance-shape", "Inspect Brotli distance context maps and tree tiers without timing")
        .dependOn(&distance_shape_run.step);
    const distance_shape_tests = b.addTest(.{
        .name = "vort-br-distance-shape-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/distance_shape_probe.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "br", .module = safe_br },
            },
        }),
        .filters = &.{"distance shape probe"},
    });
    b.step("test-br-distance-shape", "Test distance shape diagnostic option parsing")
        .dependOn(&b.addRunArtifact(distance_shape_tests).step);

    const literal_pairs = b.addExecutable(.{
        .name = "vort-br-literal-pair-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/literal_pair_probe.zig"),
            .target = target,
            .optimize = .ReleaseFast,
            .imports = &.{ .{ .name = "br", .module = br }, .{ .name = "sampling", .module = sampling } },
        }),
    });
    b.step("build-br-literal-pair-probe", "Build guarded Brotli literal pair coverage diagnostics")
        .dependOn(&b.addInstallArtifact(literal_pairs, .{}).step);
    const literal_pairs_run = b.addRunArtifact(literal_pairs);
    if (b.args) |args| literal_pairs_run.addArgs(args);
    b.step("run-br-literal-pair-probe", "Inspect greedy W10 and W11 literal pairing without throughput claims")
        .dependOn(&literal_pairs_run.step);
    const literal_pairs_tests = b.addTest(.{
        .name = "vort-br-literal-pair-probe-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/br/decode_mozilla/literal_pair_probe.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .imports = &.{ .{ .name = "br", .module = safe_br }, .{ .name = "sampling", .module = safe_sampling } },
        }),
        .filters = &.{ "literal pair probe", "Brotli literal pair diagnostic", "Brotli literal pairs" },
    });
    b.step("test-br-literal-pair-probe", "Test literal pair diagnostic options and coverage accounting")
        .dependOn(&b.addRunArtifact(literal_pairs_tests).step);
}
