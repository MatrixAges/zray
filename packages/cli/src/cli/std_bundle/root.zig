const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const Libraries = @import("../library/inputs.zig");
const locate = @import("locate.zig");
const attach_mod = @import("attach.zig");
const scan = @import("scan.zig");
pub const instance = attach_mod.instance;
pub const find = locate.find;
pub const attach = attach_mod.attach;

pub fn apply(io: std.Io, allocator: std.mem.Allocator, project: *compiler.project.Options, enabled: bool, env: ?*const std.process.Environ.Map) !?[]const u8 {
    if (!enabled) return null;

    const path = (try locate.find(io, allocator, env)) orelse return null;

    try attach_mod.attach(allocator, project, path);

    return path;
}

fn findBundlePath(project: compiler.project.Options) ?[]const u8 {
    for (project.packages) |pkg| if (pkg.compiled) |c| if (std.mem.eql(u8, c.instance, instance)) return c.artifact;
    for (project.package_scopes) |scope| for (scope.packages) |pkg| if (pkg.compiled) |c| if (std.mem.eql(u8, c.instance, instance)) return c.artifact;

    return null;
}

pub fn ensureLoaded(io: std.Io, libraries: *Libraries, project: compiler.project.Options, sources: []const compiler.project.Source, modules: []const rx.ModuleSource) !void {
    const bundle_path = findBundlePath(project) orelse return;
    var arena = std.heap.ArenaAllocator.init(libraries.allocator);

    defer arena.deinit();

    const selected = try scan.collectBundledSpecifiers(arena.allocator(), project, sources, modules, libraries.std_bundle.requested.items);

    if (selected.len == 0) return;

    try libraries.materializeSystemSlice(io, instance, bundle_path, selected);
}

pub fn hasUserCompiled(libs: []const compiler.project.compiled.Library) bool {
    for (libs) |lib| if (!std.mem.eql(u8, lib.instance, instance)) return true;

    return false;
}
