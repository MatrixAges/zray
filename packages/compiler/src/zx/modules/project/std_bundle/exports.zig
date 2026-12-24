const std = @import("std");
const catalog = @import("standard_source_catalog");
const project = @import("../../project.zig");
const compiled = project.compiled;
const FunctionImport = project.FunctionImport;
const standard_sources = project.standard_sources;

pub fn build(allocator: std.mem.Allocator, proj: *project.Project, root_paths: []const []const u8) std.mem.Allocator.Error![]const compiled.Export {
    const out = try allocator.alloc(compiled.Export, root_paths.len);
    var idx: usize = 0;

    for (catalog.full.module_metas) |meta| {
        if (!meta.bundle) continue;

        const unit = &proj.units[proj.find(root_paths[idx]).?];
        const internal = standard_sources.internalExports(meta.specifier);
        const members = try filterMembers(allocator, unit.members, internal);

        out[idx] = .{
            .name = meta.specifier,
            .path = meta.module,
            .function = unit.function,
            .types = unit.exports,
            .constants = unit.constants,
            .members = members,
        };

        idx += 1;
    }

    std.debug.assert(idx == root_paths.len);

    return out;
}

fn filterMembers(allocator: std.mem.Allocator, members: []const FunctionImport, internal: []const []const u8) std.mem.Allocator.Error![]const FunctionImport {
    if (internal.len == 0 or members.len == 0) return members;

    var filtered: std.ArrayList(FunctionImport) = .empty;

    for (members) |member| {
        const hidden = for (internal) |name| {
            if (std.mem.eql(u8, member.name, name)) break true;
        } else false;

        if (!hidden) try filtered.append(allocator, member);
    }

    return filtered.items;
}
