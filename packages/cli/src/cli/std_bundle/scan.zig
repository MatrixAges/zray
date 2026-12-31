const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const metas = compiler.project.standard_sources.module_metas;

fn markSpec(mask: *u64, prefix: []const u8, spec: []const u8, before: ?[]const u8) void {
    if (before) |raw| { const h = std.mem.trimEnd(u8, raw, " \t\r\n"); if (!std.mem.endsWith(u8, h, "from") or (h.len > 4 and (std.ascii.isAlphanumeric(h[h.len - 5]) or h[h.len - 5] == '_'))) return; }
    for (metas, 0..) |m, i| if (std.mem.eql(u8, m.specifier, spec) or (prefix.len != 0 and m.specifier.len == prefix.len + spec.len and std.mem.startsWith(u8, m.specifier, prefix) and std.mem.eql(u8, m.specifier[prefix.len..], spec)) or (prefix.len == 0 and std.mem.indexOfScalar(u8, spec, '.') != null and std.mem.eql(u8, m.specifier, spec[0..std.mem.indexOfScalar(u8, spec, '.').?]))) { mask.* |= @as(u64, 1) << @intCast(i); return; };
}

fn scanSourceImports(mask: *u64, src: []const u8) void {
    var i: usize = 0;

    while (i < src.len) switch (src[i]) {
        '/' => if (i + 1 < src.len and src[i + 1] == '/') { i = if (std.mem.indexOfScalarPos(u8, src, i + 2, '\n')) |nl| nl + 1 else src.len; } else if (i + 1 < src.len and src[i + 1] == '*') { i = if (std.mem.indexOfPos(u8, src, i + 2, "*/")) |end| end + 2 else src.len; } else { i += 1; },
        '"', '`', '\'' => {
            var end = i + 1;

            while (end < src.len) : (end += 1) if (src[end] == '\\' and end + 1 < src.len) { end += 1; } else if (src[end] == src[i]) { end += 1; break; };

            if (src[i] == '"' and end > i + 1 and src[end - 1] == '"' and std.mem.startsWith(u8, src[i + 1 .. end - 1], "std:")) markSpec(mask, "", src[i + 1 .. end - 1], src[0..i]);

            i = end;
        },
        else => i += 1,
    };
}

fn scanRxNode(mask: *u64, node: rx.ast.Node) void {
    for (node.attributes) |a| if (std.mem.startsWith(u8, a.value, "std:")) markSpec(mask, "", a.value, null) else if (std.mem.eql(u8, a.name, "capability")) markSpec(mask, "std:", a.value, null);
    for (node.children) |c| scanRxNode(mask, c);
}

pub fn collectBundledSpecifiers(allocator: std.mem.Allocator, project: compiler.project.Options, sources: []const compiler.project.Source, modules: []const rx.ModuleSource, requested: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    var mask: u64 = 0;
    var out: std.ArrayList([]const u8) = .empty;

    for (requested) |s| markSpec(&mask, "", s, null);
    for (sources) |s| scanSourceImports(&mask, s.source);
    for (modules) |m| scanRxNode(&mask, m.node);
    for (project.packages) |p| if (std.mem.startsWith(u8, p.entry, "std:") and (p.compiled == null or !std.mem.eql(u8, p.compiled.?.instance, "zxc:std"))) markSpec(&mask, "", p.entry, null);
    for (project.package_scopes) |sc| for (sc.packages) |p| if (std.mem.startsWith(u8, p.entry, "std:") and (p.compiled == null or !std.mem.eql(u8, p.compiled.?.instance, "zxc:std"))) markSpec(&mask, "", p.entry, null);
    for (metas, 0..) |m, i| if ((mask & (@as(u64, 1) << @intCast(i))) != 0) { mask |= m.deps_mask; };
    for (metas, 0..) |m, i| if (m.bundle and (mask & (@as(u64, 1) << @intCast(i))) != 0) try out.append(allocator, m.specifier);

    return out.toOwnedSlice(allocator);
}
