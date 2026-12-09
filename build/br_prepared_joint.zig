const std = @import("std");

const filters: []const []const u8 = &.{ "br prepared joint literal", "joint retained model" };

pub fn register(
    b: *std.Build,
    optimize: std.builtin.OptimizeMode,
    native_module: *std.Build.Module,
    wasm_target: std.Build.ResolvedTarget,
    wasm_record_object: *std.Build.Step.Compile,
    wasm_check: *std.Build.Step,
) void {
    const native = b.addTest(.{
        .name = "vort-br-prepared-joint-tests",
        .root_module = native_module,
        .filters = filters,
    });
    b.step("test-br-prepared-joint", "Validate prepared joint literal wires, allocation failures and public quality parity")
        .dependOn(&b.addRunArtifact(native).step);

    const wasm_module = b.createModule(.{
        .root_source_file = b.path("src/br.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .single_threaded = true,
    });
    wasm_module.addObject(wasm_record_object);
    const wasm = b.addTest(.{
        .name = "vort-br-prepared-joint-wasm-tests",
        .root_module = wasm_module,
        .filters = filters,
    });
    wasm.stack_size = 8 * 1024 * 1024;
    const run_wasm = b.addSystemCommand(&.{ "node", "tools/br/prepared_joint_wasm_gate.js" });
    run_wasm.addArtifactArg(wasm);
    b.step("test-br-prepared-joint-wasm", "Execute prepared joint literal wire, allocation and public quality contracts on 32-bit WASI")
        .dependOn(&run_wasm.step);
    wasm_check.dependOn(&wasm.step);
}
