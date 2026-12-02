const std = @import("std");
const gate = @import("codec_test_gate.zig");

/// Deflate persistent-stream resource and failure-progress contracts.
pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const compile_wasm = b.step("check-deflate-stream-resources-wasm", "Compile Deflate streaming resource contracts for WASI");
    gate.registerGate(b, target, optimize, compile_wasm, "deflate", "deflate-stream-resources", "Deflate streaming", "Validate exact encoder wires, resource limits and recovery");
    return compile_wasm;
}
