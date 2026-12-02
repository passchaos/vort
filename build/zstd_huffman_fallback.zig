const std = @import("std");
const gate = @import("codec_test_gate.zig");

/// Zstd Huffman/raw fallback planning contracts.
pub fn register(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const compile_wasm = b.step("check-zstd-huffman-fallback-wasm", "Compile Zstd Huffman fallback plans for WASI");
    gate.registerGate(b, target, optimize, compile_wasm, "zstd", "zstd-huffman-fallback", "Zstd Huffman fallback", "Validate exact fallback wires, quotas and recovery");
    return compile_wasm;
}
