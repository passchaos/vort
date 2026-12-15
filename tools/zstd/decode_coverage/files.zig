//! Protect frozen input files and the diagnostic executable during publication.
const std = @import("std");
const builtin = @import("builtin");

pub fn rejectOutputAliases(io: std.Io, allocator: std.mem.Allocator, output_path: ?[]const u8, protected_paths: []const []const u8) !void {
    const output = output_path orelse return;
    const canonical_output = std.Io.Dir.cwd().realPathFileAlloc(io, output, allocator) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(canonical_output);
    for (protected_paths) |path| {
        const canonical_protected = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
        defer allocator.free(canonical_protected);
        if (std.mem.eql(u8, canonical_output, canonical_protected)) return error.OutputAliasesProtectedFile;
        if (comptime builtin.os.tag == .linux) {
            if (std.meta.eql(try linuxIdentity(canonical_output), try linuxIdentity(canonical_protected)))
                return error.OutputAliasesProtectedFile;
        } else {
            // The portable stat API exposes no device identity. Reject a possible
            // inode alias conservatively instead of overwriting a frozen input.
            const output_stat = try std.Io.Dir.cwd().statFile(io, canonical_output, .{});
            const protected_stat = try std.Io.Dir.cwd().statFile(io, canonical_protected, .{});
            if (output_stat.inode == protected_stat.inode) return error.OutputAliasesProtectedFile;
        }
    }
}

const LinuxIdentity = struct { inode: u64, device_major: u32, device_minor: u32 };

fn linuxIdentity(path: [:0]const u8) !LinuxIdentity {
    const linux = std.os.linux;
    var stat: linux.Statx = undefined;
    switch (linux.errno(linux.statx(linux.AT.FDCWD, path.ptr, 0, .{ .INO = true }, &stat))) {
        .SUCCESS => {},
        else => return error.FileIdentityUnavailable,
    }
    if (!stat.mask.INO) return error.FileIdentityUnavailable;
    return .{ .inode = stat.ino, .device_major = stat.dev_major, .device_minor = stat.dev_minor };
}
